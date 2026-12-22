import BitChordCore
import BitChordTestSupport
import Foundation
import XCTest
@testable import Integrations

/// Google's sign-in and the hidden Drive folder, stubbed at the HTTP layer.
final class GoogleDriveAppFolderTests: XCTestCase {
    private let clientID = "123-abc.apps.googleusercontent.com"
    private let stub = URLProtocolStub()
    private let credentials = InMemoryCredentialStore()

    private func folder(now: @escaping @Sendable () -> Date = { Date() }) -> GoogleDriveAppFolder {
        GoogleDriveAppFolder(clientID: clientID, session: stub.makeSession(), credentials: credentials, now: now)
    }

    private func answerTokens(refresh: String? = nil, scope: String = GoogleOAuth.appFolderScope) {
        let extra = refresh.map { ",\"refresh_token\":\"\($0)\"" } ?? ""
        stub.register(host: "oauth2.googleapis.com", path: "/token",
                      response: .json("{\"access_token\":\"A\",\"expires_in\":3600,\"scope\":\"\(scope)\"\(extra)}"))
    }

    private func fields(_ request: URLRequest?) -> [String: String] {
        let body = request?.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return Dictionary(uniqueKeysWithValues: body.split(separator: "&").map { pair in
            let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? "" }
            return (parts[0], parts.count > 1 ? parts[1] : "")
        })
    }

    func testThePageAsksForTheHiddenFolderAloneWithPKCE() throws {
        // RFC 7636's own example.
        let attempt = GoogleOAuth.Attempt(clientID: clientID, verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", state: "S")
        let items = try XCTUnwrap(URLComponents(url: attempt.pageURL(hint: "a@b.it"), resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["scope"], "https://www.googleapis.com/auth/drive.appdata")
        XCTAssertEqual(query["code_challenge"], "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertEqual(query["code_challenge_method"], "S256")
        XCTAssertEqual(query["redirect_uri"], "com.googleusercontent.apps.123-abc:/oauth2redirect")
        XCTAssertEqual(query["login_hint"], "a@b.it")
        XCTAssertFalse(try XCTUnwrap(URLComponents(url: attempt.pageURL(hint: "@handle"), resolvingAgainstBaseURL: false)?.queryItems)
            .contains { $0.name == "login_hint" }, "a YouTube handle isn't an address")
    }

    func testAnAnswerToAnotherAttemptIsRefused() throws {
        let attempt = GoogleOAuth.Attempt(clientID: clientID, verifier: "V", state: "S")
        let base = attempt.callbackScheme + ":/oauth2redirect"
        XCTAssertEqual(try attempt.code(from: URL(string: base + "?state=S&code=C")!), "C")
        XCTAssertThrowsError(try attempt.code(from: URL(string: base + "?state=X&code=C")!))
        XCTAssertThrowsError(try attempt.code(from: URL(string: base + "?state=S&error=access_denied")!)) {
            XCTAssertEqual($0 as? GoogleDriveError, .declined)
        }
    }

    func testSigningInKeepsOnlyTheLastingSignIn() async throws {
        answerTokens(refresh: "R/1+x")
        let drive = folder()
        let attempt = GoogleOAuth.Attempt(clientID: clientID, verifier: "V", state: "S")
        XCTAssertFalse(try drive.isSignedIn())
        try await drive.signIn(attempt, callback: URL(string: attempt.callbackScheme + ":/oauth2redirect?state=S&code=4%2Fabc")!)
        XCTAssertTrue(try drive.isSignedIn())
        XCTAssertEqual(try credentials.string(forKey: GoogleDriveAppFolder.credentialKey), "R/1+x")
        let sent = fields(stub.requests.first)
        XCTAssertEqual(sent["code"], "4/abc")
        XCTAssertEqual(sent["code_verifier"], "V")
        XCTAssertNil(sent["client_secret"])
    }

    func testAnUntickedPermissionIsNotASignIn() async throws {
        answerTokens(refresh: "R", scope: "openid")
        let drive = folder()
        let attempt = GoogleOAuth.Attempt(clientID: clientID, verifier: "V", state: "S")
        do {
            try await drive.signIn(attempt, callback: URL(string: attempt.callbackScheme + ":/oauth2redirect?state=S&code=C")!)
            XCTFail("expected declined")
        } catch { XCTAssertEqual(error as? GoogleDriveError, .declined) }
        XCTAssertFalse(try drive.isSignedIn())
    }

    func testListingFollowsPagesInsideTheHiddenFolder() async throws {
        try credentials.setString("R", forKey: GoogleDriveAppFolder.credentialKey)
        answerTokens()
        stub.register(host: "www.googleapis.com", path: "/drive/v3/files") { request in
            request.url!.query()!.contains("pageToken=N")
                ? .json(#"{"files":[{"id":"2","name":"b"}]}"#)
                : .json(#"{"nextPageToken":"N","files":[{"id":"1","name":"a","appProperties":{"kind":"state"}}]}"#)
        }
        let files = try await folder().list()
        XCTAssertEqual(files, [GoogleDriveFile(id: "1", name: "a", properties: ["kind": "state"]), GoogleDriveFile(id: "2", name: "b")])
        let asked = stub.requests(toPath: "/drive/v3/files")
        XCTAssertTrue(asked.allSatisfy { $0.url!.query()!.contains("spaces=appDataFolder") })
        XCTAssertEqual(asked.first?.value(forHTTPHeaderField: "Authorization"), "Bearer A")
        XCTAssertEqual(stub.requests(toPath: "/token").count, 1, "one token serves both pages")
    }

    func testANewFileGoesInTheFolderAndAnOldOneIsWrittenOver() async throws {
        try credentials.setString("R", forKey: GoogleDriveAppFolder.credentialKey)
        answerTokens()
        stub.register(matching: { $0.url?.host() == "www.googleapis.com" }) { _ in .json(#"{"id":"9","name":"n"}"#) }
        let drive = folder()
        try await drive.upload(Data("bytes".utf8), name: "n", properties: ["k": "v"])
        try await drive.upload(Data("bytes".utf8), name: "n", properties: ["k": "v"], replacing: "9")
        let sent = stub.requests.filter { $0.url?.host() == "www.googleapis.com" }
        XCTAssertEqual(sent.map(\.httpMethod), ["POST", "PATCH"])
        XCTAssertEqual(sent.last?.url?.path(), "/upload/drive/v3/files/9")
        let bodies = sent.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) }
        XCTAssertTrue(bodies[0].contains(#""parents":["appDataFolder"]"#))
        XCTAssertFalse(bodies[1].contains("parents"), "Drive refuses parents on an update")
        XCTAssertTrue(bodies[0].contains("\r\n\r\nbytes\r\n--"))
    }

    func testARefusedTokenIsRenewedOnceAndARevokedSignInIsNamed() async throws {
        try credentials.setString("R", forKey: GoogleDriveAppFolder.credentialKey)
        answerTokens()
        stub.register(host: "www.googleapis.com", response: .status(401))
        let drive = folder()
        do { _ = try await drive.list(); XCTFail("expected a refusal") } catch {
            XCTAssertEqual(error as? GoogleDriveError, .http(401, reason: ""))
        }
        XCTAssertEqual(stub.requests(toPath: "/drive/v3/files").count, 2)
        stub.register(host: "oauth2.googleapis.com", path: "/token", response: .json(#"{"error":"invalid_grant"}"#, status: 400))
        do { _ = try await folder().list(); XCTFail("expected signedOut") } catch {
            XCTAssertEqual(error as? GoogleDriveError, .signedOut)
        }
    }

    func testAFullDriveIsNamedAndAFileAlreadyGoneIsDeleted() async throws {
        try credentials.setString("R", forKey: GoogleDriveAppFolder.credentialKey)
        answerTokens()
        stub.register(host: "www.googleapis.com", method: "POST",
                      response: .json(#"{"error":{"errors":[{"reason":"storageQuotaExceeded"}]}}"#, status: 403))
        stub.register(host: "www.googleapis.com", method: "DELETE", response: .status(404))
        let drive = folder()
        do { try await drive.upload(Data(), name: "n", properties: [:]); XCTFail("expected storageFull") } catch {
            XCTAssertEqual(error as? GoogleDriveError, .storageFull)
        }
        try await drive.delete("9")
    }
}
