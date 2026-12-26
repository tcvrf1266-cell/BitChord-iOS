import BitChordCore
import CryptoKit
import Foundation

// The hidden folder Google Drive keeps for each app (`appDataFolder`): where the profile sync
// keeps its copy. Only this app can read it, the listener's other Drive apps can't, and it doesn't
// show among their files. Sign-in is Google's standard flow for installed apps (OAuth 2.0 with
// PKCE, in the system's browser sheet: Google refuses it inside a web view), asking for this
// folder and nothing else.

public enum GoogleDriveError: Error, Hashable, Sendable {
    /// No sign-in on this device, or Google no longer accepts it (revoked, or unused for months).
    case signedOut
    /// The listener closed Google's page or said no.
    case declined
    case storageFull
    case http(Int, reason: String)
    case malformed
}

/// The pieces of the sign-in that need no network.
public enum GoogleOAuth {
    public static let appFolderScope = "https://www.googleapis.com/auth/drive.appdata"
    static let authorizeEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    static let revokeEndpoint = URL(string: "https://oauth2.googleapis.com/revoke")!

    /// One attempt at signing in: what is sent with the page and checked when it comes back.
    public struct Attempt: Hashable, Sendable {
        public let clientID: String
        public let verifier: String
        public let state: String

        public init(clientID: String) {
            self.init(clientID: clientID, verifier: GoogleOAuth.random(), state: GoogleOAuth.random())
        }

        init(clientID: String, verifier: String, state: String) {
            self.clientID = clientID
            self.verifier = verifier
            self.state = state
        }

        /// The scheme an iOS client is called back on: its id, reversed.
        public var callbackScheme: String {
            "com.googleusercontent.apps." + clientID.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
        }

        var redirectURI: String { callbackScheme + ":/oauth2redirect" }

        /// Google's page. `hint` (an email address) skips the account chooser.
        public func pageURL(hint: String? = nil) -> URL {
            var components = URLComponents(string: GoogleOAuth.authorizeEndpoint)!
            var items = [
                URLQueryItem(name: "client_id", value: clientID),
                URLQueryItem(name: "redirect_uri", value: redirectURI),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "scope", value: GoogleOAuth.appFolderScope),
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "code_challenge", value: GoogleOAuth.challenge(for: verifier)),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
            ]
            if let hint, hint.contains("@"), hint.contains("."), !hint.hasPrefix("@") {
                items.append(URLQueryItem(name: "login_hint", value: hint))
            }
            components.queryItems = items
            return components.url!
        }

        /// The one-time code in the address Google came back on.
        public func code(from callback: URL) throws -> String {
            let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
            guard value("state") == state else { throw GoogleDriveError.malformed }
            if value("error") != nil { throw GoogleDriveError.declined }
            guard let code = value("code"), !code.isEmpty else { throw GoogleDriveError.malformed }
            return code
        }
    }

    static func random() -> String {
        base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func form(_ fields: [(String, String)]) -> Data {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return Data(fields.map { name, value in
            name + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&").utf8)
    }
}

/// A file in the app's folder, as a listing names it.
public struct GoogleDriveFile: Hashable, Sendable {
    public var id: String
    public var name: String
    /// The app's own notes on the file (up to 124 bytes each, name included).
    public var properties: [String: String]

    public init(id: String, name: String, properties: [String: String] = [:]) {
        self.id = id
        self.name = name
        self.properties = properties
    }
}

/// Whose Drive this is.
public struct GoogleDriveOwner: Codable, Hashable, Sendable {
    /// Google's lasting id for the account.
    public var id: String
    public var email: String

    public init(id: String, email: String) {
        self.id = id
        self.email = email
    }
}

/// The app's hidden folder on one Google account: sign-in, and the four calls the sync makes.
public actor GoogleDriveAppFolder {
    public static let credentialKey = "google_drive_refresh_token"

    private let clientID: String
    private let session: URLSession
    private let credentials: any CredentialStoring
    private let now: @Sendable () -> Date
    /// Good for about an hour, never written down.
    private var access: (token: String, until: Date)?

    public init(clientID: String, session: URLSession = BitChordHTTP.session,
                credentials: any CredentialStoring = KeychainStore(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.clientID = clientID
        self.session = session
        self.credentials = credentials
        self.now = now
    }

    // MARK: Sign-in

    /// Whether this device holds a sign-in. Throws when the Keychain can't be read, which is not
    /// the same as holding none.
    public nonisolated func isSignedIn() throws -> Bool {
        try credentials.string(forKey: Self.credentialKey) != nil
    }

    /// Trades the code from Google's page for a lasting sign-in.
    public func signIn(_ attempt: GoogleOAuth.Attempt, callback: URL) async throws {
        let reply = try await token([
            ("client_id", clientID), ("code", try attempt.code(from: callback)), ("code_verifier", attempt.verifier),
            ("redirect_uri", attempt.redirectURI), ("grant_type", "authorization_code"),
        ])
        // Google's page can come back without the folder when the listener left it unticked.
        if let scope = reply.scope, !scope.split(separator: " ").contains(Substring(GoogleOAuth.appFolderScope)) {
            throw GoogleDriveError.declined
        }
        guard let refresh = reply.refresh_token else { throw GoogleDriveError.malformed }
        try credentials.setString(refresh, forKey: Self.credentialKey)
        keep(reply)
    }

    /// Forgets the sign-in here. The shared copy stays on the account, and other devices stay
    /// connected (Google's revocation would sign every one of them out).
    public func signOut() throws {
        access = nil
        try credentials.setString(nil, forKey: Self.credentialKey)
    }

    private struct TokenReply: Decodable {
        var access_token: String
        var expires_in: Double?
        var refresh_token: String?
        var scope: String?
    }

    private func keep(_ reply: TokenReply) {
        access = (reply.access_token, now().addingTimeInterval((reply.expires_in ?? 3_600) - 60))
    }

    private func accessToken() async throws -> String {
        if let access, access.until > now() { return access.token }
        guard let refresh = try credentials.string(forKey: Self.credentialKey) else { throw GoogleDriveError.signedOut }
        let reply = try await token([("client_id", clientID), ("refresh_token", refresh), ("grant_type", "refresh_token")])
        keep(reply)
        return reply.access_token
    }

    private func token(_ fields: [(String, String)]) async throws -> TokenReply {
        var request = URLRequest(url: GoogleOAuth.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = GoogleOAuth.form(fields)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            struct Refusal: Decodable { var error: String? }
            let reason = (try? JSONDecoder().decode(Refusal.self, from: data))?.error ?? ""
            throw reason == "invalid_grant" ? GoogleDriveError.signedOut : .http(status, reason: reason)
        }
        guard let reply = try? JSONDecoder().decode(TokenReply.self, from: data) else { throw GoogleDriveError.malformed }
        return reply
    }

    // MARK: Files

    private static let api = "https://www.googleapis.com/drive/v3"
    private static let uploads = "https://www.googleapis.com/upload/drive/v3"

    public func owner() async throws -> GoogleDriveOwner {
        struct Reply: Decodable {
            struct User: Decodable { var permissionId: String?; var emailAddress: String? }
            var user: User
        }
        let data = try await call("GET", Self.api + "/about", query: ["fields": "user(permissionId,emailAddress)"])
        guard let user = (try? JSONDecoder().decode(Reply.self, from: data))?.user,
              let id = user.permissionId ?? user.emailAddress else { throw GoogleDriveError.malformed }
        return GoogleDriveOwner(id: id, email: user.emailAddress ?? "")
    }

    public func list() async throws -> [GoogleDriveFile] {
        struct Reply: Decodable { var nextPageToken: String?; var files: [Entry] }
        var files: [GoogleDriveFile] = []
        var page: String?
        repeat {
            var query = ["spaces": "appDataFolder", "pageSize": "1000", "orderBy": "createdTime",
                         "fields": "nextPageToken,files(id,name,appProperties)"]
            query["pageToken"] = page
            let data = try await call("GET", Self.api + "/files", query: query)
            guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw GoogleDriveError.malformed }
            files += reply.files.map(\.file)
            page = reply.nextPageToken
        } while page != nil
        return files
    }

    public func download(_ id: String) async throws -> Data {
        try await call("GET", Self.api + "/files/" + id, query: ["alt": "media"])
    }

    /// Writes a new file, or over `replacing`.
    @discardableResult
    public func upload(_ data: Data, name: String, properties: [String: String], replacing id: String? = nil) async throws -> GoogleDriveFile {
        struct Metadata: Encodable { var name: String; var appProperties: [String: String]; var parents: [String]? }
        let boundary = "bitchord-" + UUID().uuidString
        var body = Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
        body += try JSONEncoder().encode(Metadata(name: name, appProperties: properties, parents: id == nil ? ["appDataFolder"] : nil))
        body += Data("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        body += data
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        let reply = try await call(id == nil ? "POST" : "PATCH", Self.uploads + "/files" + (id.map { "/" + $0 } ?? ""),
                                   query: ["uploadType": "multipart", "fields": "id,name,appProperties"],
                                   body: body, contentType: "multipart/related; boundary=\(boundary)")
        guard let entry = try? JSONDecoder().decode(Entry.self, from: reply) else { throw GoogleDriveError.malformed }
        return entry.file
    }

    public func delete(_ id: String) async throws {
        do {
            _ = try await call("DELETE", Self.api + "/files/" + id)
        } catch GoogleDriveError.http(404, _) {
            // Another device got there first.
        }
    }

    private struct Entry: Decodable {
        var id: String
        var name: String
        var appProperties: [String: String]?
        var file: GoogleDriveFile { GoogleDriveFile(id: id, name: name, properties: appProperties ?? [:]) }
    }

    private func call(_ method: String, _ address: String, query: [String: String] = [:],
                      body: Data? = nil, contentType: String? = nil) async throws -> Data {
        var components = URLComponents(string: address)!
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.httpBody = body
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }

        var retried = false
        while true {
            request.setValue("Bearer " + (try await accessToken()), forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) { return data }
            if status == 401, !retried {
                // The hour ran out early: once more with a fresh token.
                access = nil
                retried = true
                continue
            }
            struct Refusal: Decodable {
                struct Body: Decodable { struct Item: Decodable { var reason: String? }; var errors: [Item]? }
                var error: Body
            }
            let reason = (try? JSONDecoder().decode(Refusal.self, from: data))?.error.errors?.first?.reason ?? ""
            throw reason == "storageQuotaExceeded" ? GoogleDriveError.storageFull : .http(status, reason: reason)
        }
    }
}
