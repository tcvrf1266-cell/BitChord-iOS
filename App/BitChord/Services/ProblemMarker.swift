import AppIntents
import BitChordCore
import Connect
import Foundation

/// The listener's "it happened just now": one line in the diagnostic log at the moment a problem is
/// heard or seen, with what was playing, where, and the session's tallies.
///
/// A test report used to read "it stuttered at some point in the second song", which left a log of
/// thousands of lines to search by guesswork. A mark pins the moment, so reading the log starts from
/// the seconds around it. Reachable from the player's song menu and, without opening the app, from a
/// shortcut (``MarkProblemIntent``) that Back Tap, the Action button or Siri can run.
@MainActor
enum ProblemMarker {
    static let category = "Mark"
    private static var count = 0

    /// Writes the mark and returns its number in this session.
    @discardableResult
    static func mark(from origin: String) -> Int {
        count += 1
        DiagnosticCounters.shared.bump(DiagnosticCounter.userMark)
        let model = AppModel.current
        let player = model?.player
        var parts = ["MARK #\(count) from \(origin)"]
        if let player, let song = player.currentSong {
            parts.append("'\(song.title)' at \(String(format: "%.1f", player.position))s, \(player.isPlaying ? "playing" : "paused")\(player.remote?.peer.map { " on \($0.name)" } ?? "")")
        } else {
            parts.append("nothing playing")
        }
        parts.append(AppHealthMonitor.snapshot())
        parts.append(AppHealthMonitor.tallies(network: model?.network.status))
        TrackLog.w(category, parts.joined(separator: " · "), about: player?.currentSong?.videoId)
        return count
    }
}

/// "Mark a problem": the shortcut form of ``ProblemMarker``, run without opening the app.
struct MarkProblemIntent: AppIntent {
    static var title = LocalizedStringResource("mark_problem", defaultValue: "Mark a problem here", table: "Localizable")
    static var description = IntentDescription(LocalizedStringResource(
        "mark_problem_description",
        defaultValue: "Writes a marker into the diagnostic log at this moment, with the track and position playing, so the problem can be found in the log.",
        table: "Localizable"
    ))
    static var openAppWhenRun = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let number = ProblemMarker.mark(from: "shortcut")
        return .result(dialog: IntentDialog(stringLiteral: L10n.problemMarked(number)))
    }
}

extension L10n {
    /// Mark a problem here
    static var markProblem: String { tr("mark_problem") }
    /// Marked in the log · #%1$lld
    static func problemMarked(_ number: Int) -> String {
        String(format: tr("problem_marked"), locale: LanguageBundle.locale, number)
    }
}
