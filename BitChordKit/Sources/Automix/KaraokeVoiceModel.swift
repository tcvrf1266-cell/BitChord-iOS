import CryptoKit
import Foundation

/// The karaoke slider's high-quality voice model on disk: SCNet (MIT, github.com/starrytong/SCNet;
/// this 8-bit ONNX build from the Android BitChord v1.11.1 release). Not in the app: the listener
/// downloads it from Settings and can delete it there. A file is only installed once its size and
/// SHA-256 are the known ones, so a cut-off or altered download never reaches the runtime.
public enum KaraokeVoiceModel {
    public static let remoteURL = URL(string: "https://github.com/kushagrasinghx/BitChord/releases/download/v1.11.1/model_stems_scnet_q8.onnx")!
    public static let byteCount = 26_844_182
    static let digest = "2b7ea1b451dc18a4c51d25ffbd4e4b3d4570bd9a1798425ba421f05b29abede5"

    public enum InstallError: Error { case notTheModel }

    /// Kept out of the caches the system may empty and out of backups (it can be downloaded again).
    public static var defaultDirectory: URL { URL.applicationSupportDirectory.appending(path: "KaraokeModel") }

    public static func fileURL(in directory: URL = defaultDirectory) -> URL {
        directory.appending(path: "voice-scnet-q8.onnx")
    }

    /// The model's file, or nil when it isn't installed.
    public static func installedURL(in directory: URL = defaultDirectory) -> URL? {
        let file = fileURL(in: directory)
        return size(of: file) == byteCount ? file : nil
    }

    /// Checks a finished download and moves it into place. Reads the whole file: not on the main thread.
    public static func install(_ download: URL, in directory: URL = defaultDirectory) throws {
        guard isTheModel(download) else { throw InstallError.notTheModel }
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let file = fileURL(in: directory)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: download, to: file)
    }

    public static func delete(in directory: URL = defaultDirectory) throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }

    static func isTheModel(_ file: URL, byteCount: Int = byteCount, digest: String = digest) -> Bool {
        guard size(of: file) == byteCount, let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == digest
    }

    private static func size(of file: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int
    }
}
