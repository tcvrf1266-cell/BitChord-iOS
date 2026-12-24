import CryptoKit
import Foundation

/// Connect's cryptography, byte for byte what Android's ConnectCrypto.kt and the desktop's
/// connect/crypto.ts do (ConnectCryptoTests holds the vector all three share).
///
/// - **Pairing** is an ephemeral P-256 ECDH. Both screens show six digits taken from the shared
///   secret and everything both sides said, so a device in the middle shows different ones.
/// - **Each connection** derives two AES-256-GCM keys from the pairing key and both hellos'
///   nonces, one per direction, so a recorded session can't be replayed into a new one.
/// - **The profile's secret** (this app's addition) stands in for a pairing between devices of one
///   listener: each proves it in its hello, and the pairing key comes out of it and both ids.
public enum ConnectCrypto {
    static let nonceBytes = 16
    private static let pairContext = Data("bitchord-connect/v1 pair".utf8)
    private static let keyInfo = Data("bitchord-connect/v1 key".utf8)
    private static let sessionInfo = Data("bitchord-connect/v1 session".utf8)
    private static let accountContext = Data("bitchord-connect/v1 account".utf8)
    private static let accountKeyInfo = Data("bitchord-connect/v1 account key".utf8)

    public static func random(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    public static func randomID() -> String { random(12).map { String(format: "%02x", $0) }.joined() }

    /// The shared X coordinate, 32 bytes.
    static func agree(_ own: P256.KeyAgreement.PrivateKey, peer: Data) throws -> Data {
        let key = try P256.KeyAgreement.PublicKey(x963Representation: peer)
        return try own.sharedSecretFromKeyAgreement(with: key).withUnsafeBytes { Data($0) }
    }

    /// What both sides hash: who they are and what they said, the dialler first.
    static func transcript(clientId: String, serverId: String, clientNonce: Data, serverNonce: Data, clientKey: Data, serverKey: Data) -> Data {
        var hash = SHA256()
        for part in [pairContext, Data(clientId.utf8), Data(serverId.utf8)] {
            hash.update(data: part)
            hash.update(data: Data([0]))
        }
        for part in [clientNonce, serverNonce, clientKey, serverKey] { hash.update(data: part) }
        return Data(hash.finalize())
    }

    /// The six digits both screens show.
    static func pairingCode(shared: Data, transcript: Data) -> String {
        let mac = hmac(shared, transcript)
        let number = mac.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } & 0x7fff_ffff
        let digits = String(number % 1_000_000)
        return String(repeating: "0", count: 6 - digits.count) + digits
    }

    static func pairingKey(shared: Data, transcript: Data) -> Data {
        hkdf(shared, salt: transcript, info: keyInfo, count: 32)
    }

    /// The dialler's sending key and the listener's, in that order.
    static func sessionKeys(pairingKey: Data, clientNonce: Data, serverNonce: Data) -> (client: Data, server: Data) {
        let keys = hkdf(pairingKey, salt: clientNonce + serverNonce, info: sessionInfo, count: 64)
        return (Data(keys.prefix(32)), Data(keys.suffix(32)))
    }

    // MARK: The profile's secret

    public enum Role: String, Sendable { case dialler, listener }

    /// Shows the other side this device holds the secret, without showing the secret or anything
    /// that repeats from one connection to the next.
    static func accountProof(secret: Data, role: Role, id: String, nonces: [Data]) -> String {
        var message = accountContext + Data([0]) + Data(role.rawValue.utf8) + Data([0]) + Data(id.utf8) + Data([0])
        for nonce in nonces { message += nonce }
        return hmac(secret, message).base64EncodedString()
    }

    static func provesAccount(_ proof: String?, secret: Data, role: Role, id: String, nonces: [Data]) -> Bool {
        guard let proof, let given = Data(base64Encoded: proof), given.count == 32 else { return false }
        let expected = Data(base64Encoded: accountProof(secret: secret, role: role, id: id, nonces: nonces)) ?? Data()
        // Constant time: every byte is looked at.
        return zip(given, expected).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// The pairing key two devices of one listener share: the same whichever of them dials.
    static func accountKey(secret: Data, _ first: String, _ second: String) -> Data {
        let ids = [first, second].sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
        let salt = Data(SHA256.hash(data: Data(ids[0].utf8) + Data([0]) + Data(ids[1].utf8)))
        return hkdf(secret, salt: salt, info: accountKeyInfo, count: 32)
    }

    // MARK: Primitives

    private static func hmac(_ key: Data, _ message: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key)))
    }

    private static func hkdf(_ input: Data, salt: Data, info: Data, count: Int) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: input), salt: salt, info: info, outputByteCount: count)
            .withUnsafeBytes { Data($0) }
    }
}

/// One connection's two directions: seals with an ever-rising counter, opens only frames above the
/// last. A frame is the 8-byte counter, then the sealed JSON and its tag.
final class ConnectChannel: @unchecked Sendable {
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private let lock = NSLock()
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    init(sendKey: Data, receiveKey: Data) {
        self.sendKey = SymmetricKey(data: sendKey)
        self.receiveKey = SymmetricKey(data: receiveKey)
    }

    /// Seals and hands the frame to `deliver` before the next one can be sealed, so frames leave in
    /// the order of their counters.
    func seal(_ plain: Data, deliver: (Data) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        sent += 1
        let counter = Self.bytes(sent)
        let box = try AES.GCM.seal(plain, using: sendKey, nonce: AES.GCM.Nonce(data: Data(count: 4) + counter))
        deliver(counter + box.ciphertext + box.tag)
    }

    /// Nil for anything forged, damaged or replayed.
    func open(_ frame: Data) -> Data? {
        let frame = Data(frame)
        guard frame.count >= 8 + 16 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let counter = frame.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard counter > received,
              let nonce = try? AES.GCM.Nonce(data: Data(count: 4) + frame.prefix(8)),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: frame.dropFirst(8).dropLast(16), tag: frame.suffix(16)),
              let plain = try? AES.GCM.open(box, using: receiveKey) else { return nil }
        received = counter
        return plain
    }

    private static func bytes(_ value: UInt64) -> Data {
        Data((0..<8).map { UInt8(truncatingIfNeeded: value >> (56 - 8 * $0)) })
    }
}
