import Automix
import BitChordCore
import Foundation
import Observation

/// The high-quality karaoke model's download, for its row in Settings. Nothing is fetched unless
/// the listener asks here, on whatever connection they are on.
@MainActor @Observable
final class KaraokeModelDownload {
    enum State: Equatable {
        case notInstalled
        case downloading(Double)
        case installed
    }

    private(set) var state: State
    /// The last download failed; cleared by the next one.
    private(set) var failed = false
    /// Called after the model was installed or deleted.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?

    init() {
        state = KaraokeVoiceModel.installedURL() == nil ? .notInstalled : .installed
    }

    func start() {
        guard state == .notInstalled else { return }
        failed = false
        state = .downloading(0)
        DebugLog.i("Karaoke", "karaoke model: download started")
        task = Task { [weak self] in
            let watcher = DownloadWatcher { [weak self] fraction in
                Task { @MainActor [weak self] in
                    guard let self, case .downloading(let before) = self.state, fraction - before >= 0.01 else { return }
                    self.state = .downloading(fraction)
                }
            }
            do {
                let (file, response) = try await URLSession.shared.download(from: KaraokeVoiceModel.remoteURL, delegate: watcher)
                defer { try? FileManager.default.removeItem(at: file) }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                try await Task.detached(priority: .utility) { try KaraokeVoiceModel.install(file) }.value
                // Cancelled while it was being checked: the listener doesn't want it.
                if Task.isCancelled {
                    try? KaraokeVoiceModel.delete()
                    return
                }
                self?.finish(.installed, "installed")
                self?.onChange?()
            } catch {
                guard !Task.isCancelled else { return }
                self?.failed = true
                self?.finish(.notInstalled, "download failed (\(error))")
            }
        }
    }

    func cancel() {
        guard case .downloading = state else { return }
        task?.cancel()
        finish(.notInstalled, "download cancelled")
    }

    func delete() {
        guard state == .installed else { return }
        do {
            try KaraokeVoiceModel.delete()
            finish(.notInstalled, "deleted")
        } catch {
            DebugLog.w("Karaoke", "karaoke model: could not be deleted (\(error))")
        }
        onChange?()
    }

    private func finish(_ state: State, _ what: String) {
        task = nil
        self.state = state
        DebugLog.i("Karaoke", "karaoke model: \(what)")
    }
}

/// Follows a download task's progress (the async download call doesn't report it by itself).
private final class DownloadWatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let report = self.report
        observation = task.progress.observe(\.fractionCompleted) { progress, _ in report(progress.fractionCompleted) }
    }
}
