import Foundation
/// No JavaScriptCore on Linux: nothing can be solved, and the tests that solve are left to the Mac.
final class PlayerScriptRuntime {
    static let closingMarker = "})(_yt_player);"
    let hash: String = ""
    let config: PlayerScriptConfig
    init(hash: String, playerSource: String, config: PlayerScriptConfig) throws { self.config = config; throw CocoaError(.featureUnsupported) }
    func decipherSignature(_ scrambled: String) throws -> String { throw CocoaError(.featureUnsupported) }
    func transformN(_ value: String) throws -> String { throw CocoaError(.featureUnsupported) }
}
