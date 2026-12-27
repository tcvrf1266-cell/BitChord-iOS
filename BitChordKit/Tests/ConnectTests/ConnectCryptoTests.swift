import CryptoKit
import XCTest
@testable import Connect

/// The vector Android's ConnectCryptoTest and the PC's crypto.test.ts share: a difference here is an
/// iPhone that can't pair with either.
final class ConnectCryptoTests: XCTestCase {
    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    private let clientNonce = Data(0x00...0x0F)
    private let serverNonce = Data(0x10...0x1F)

    func testPairingAgreesWithTheOtherApps() throws {
        let client = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x11, count: 32))
        let server = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x22, count: 32))
        let clientKey = client.publicKey.x963Representation
        let serverKey = server.publicKey.x963Representation
        XCTAssertEqual(hex(clientKey), "040217e617f0b6443928278f96999e69a23a4f2c152bdf6d6cdf66e5b80282d4ed194a7debcb97712d2dda3ca85aa8765a56f45fc758599652f2897c65306e5794")
        let shared = try ConnectCrypto.agree(client, peer: serverKey)
        XCTAssertEqual(shared, try ConnectCrypto.agree(server, peer: clientKey))
        XCTAssertEqual(hex(shared), "ccfc261f58193c98ca4ad4a53bbac6f0ee29bc4d48438090446908622ca79af6")

        let transcript = ConnectCrypto.transcript(clientId: "pc-1", serverId: "phone-1", clientNonce: clientNonce, serverNonce: serverNonce,
                                                  clientKey: clientKey, serverKey: serverKey)
        XCTAssertEqual(hex(transcript), "917f3df64a233368e3e6fd15c9a0299a88097a7e5f5c85373af37c212eb2cecd")
        XCTAssertEqual(ConnectCrypto.pairingCode(shared: shared, transcript: transcript), "015679")

        let key = ConnectCrypto.pairingKey(shared: shared, transcript: transcript)
        XCTAssertEqual(hex(key), "4395c41fe2edb50476682d294cc441beb83c3721cb756b86afe3a516db84d6bb")
        let session = ConnectCrypto.sessionKeys(pairingKey: key, clientNonce: clientNonce, serverNonce: serverNonce)
        XCTAssertEqual(hex(session.client), "5a1cc364da8fec0cff7e5e1e14bab99412c950ea5b07f52ebad3144feed8c4cd")
        XCTAssertEqual(hex(session.server), "5e0773202f352971f0ee9669dadf26d312e69dcb487e563f048af3bf45471565")

        var frame = Data()
        try ConnectChannel(sendKey: session.client, receiveKey: session.server).seal(Data(#"{"t":"ready"}"#.utf8)) { frame = $0 }
        XCTAssertEqual(hex(frame), "0000000000000001127adc3851297a36a8a24bdb9988b8f379cba30a0503bff86b86cd81b0")
        let phone = ConnectChannel(sendKey: session.server, receiveKey: session.client)
        XCTAssertEqual(phone.open(frame), Data(#"{"t":"ready"}"#.utf8))
        XCTAssertNil(phone.open(frame), "a frame played back is refused")
    }

    func testAProofHoldsOnlyForItsSecretRoleDeviceAndNonces() {
        let secret = Data(repeating: 7, count: 32)
        let proof = ConnectCrypto.accountProof(secret: secret, role: .dialler, id: "ipad", nonces: [clientNonce])
        func holds(_ secret: Data, _ role: ConnectCrypto.Role, _ id: String, _ nonces: [Data]) -> Bool {
            ConnectCrypto.provesAccount(proof, secret: secret, role: role, id: id, nonces: nonces)
        }
        XCTAssertTrue(holds(secret, .dialler, "ipad", [clientNonce]))
        XCTAssertFalse(holds(Data(repeating: 8, count: 32), .dialler, "ipad", [clientNonce]))
        XCTAssertFalse(holds(secret, .listener, "ipad", [clientNonce]))
        XCTAssertFalse(holds(secret, .dialler, "tv", [clientNonce]))
        XCTAssertFalse(holds(secret, .dialler, "ipad", [serverNonce]))
        XCTAssertFalse(ConnectCrypto.provesAccount(nil, secret: secret, role: .dialler, id: "ipad", nonces: [clientNonce]))
        XCTAssertEqual(ConnectCrypto.accountKey(secret: secret, "a", "b"), ConnectCrypto.accountKey(secret: secret, "b", "a"))
    }

    /// Pins the format for the TV app, which has to produce the same bytes.
    func testTheProfileVector() {
        let secret = Data(repeating: 0x33, count: 32)
        XCTAssertEqual(ConnectCrypto.accountProof(secret: secret, role: .dialler, id: "iphone-1", nonces: [clientNonce]),
                       "of7laSFpbtA7ggOdCCeQzFX+mld5WX3I2gwhwWz95No=")
        XCTAssertEqual(ConnectCrypto.accountProof(secret: secret, role: .listener, id: "tv-1", nonces: [clientNonce, serverNonce]),
                       "3KmC7sJPs3ECT3iZbjCh9M2JeYYMylkyycR+W9d+geg=")
        XCTAssertEqual(hex(ConnectCrypto.accountKey(secret: secret, "tv-1", "iphone-1")),
                       "02af0eaffff0a3988bcab22b22ee851ec56ab76c41bd584cdc3782d777c507a8")
    }
}
