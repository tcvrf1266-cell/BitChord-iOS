import BitChordCore
import Foundation
import MetricKit
import os
import Sources
import UIKit

/// Puts what the system knows about the app's health into the diagnostic log, so a log taken after
/// a freeze or a restart says what happened instead of just stopping.
///
/// - MetricKit's crash, hang, CPU and disk-write reports for earlier runs (iOS hands them over at
///   the next launch) and its daily exit counts, which tell a memory kill from a crash from the
///   watchdog. iOS only collects these when the phone shares analytics with app developers.
/// - The main thread not answering for two seconds or more while the app is on screen.
/// - Memory warnings with the app's footprint. Automix analysis pauses for a minute after one,
///   because a whole-track decode is the largest allocation the app makes and an analysis is
///   worth less than the process.
/// - Thermal state changes, and a line every five minutes while music plays or the app is open.
@MainActor
final class AppHealthMonitor {
    static let shared = AppHealthMonitor()

    nonisolated static let category = "Health"
    /// Read by the Automix analyzer's stop check: true for a while after memory ran low.
    nonisolated static let analysisHold = AtomicFlag(false)
    static let holdSeconds: Double = 60
    static let heartbeatSeconds: TimeInterval = 300

    private var started = false
    private let receiver = MetricReceiver()
    private let stallWatch = MainThreadStallWatch()
    private var observers: [NSObjectProtocol] = []
    private var pressure: DispatchSourceMemoryPressure?
    private var heartbeat: Timer?
    private var holdRelease: Task<Void, Never>?

    func start() {
        guard !started else { return }
        started = true
        MXMetricManager.shared.add(receiver)

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppHealthMonitor.shared.memoryLow("memory warning") }
        })
        observers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppHealthMonitor.shared.thermalChanged() }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppHealthMonitor.shared.stallWatch.start() }
        })
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppHealthMonitor.shared.stallWatch.stop() }
        })

        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical, .normal], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                let monitor = AppHealthMonitor.shared
                guard let event = monitor.pressure?.data else { return }
                monitor.pressureChanged(event)
            }
        }
        source.activate()
        pressure = source

        let timer = Timer(timeInterval: Self.heartbeatSeconds, repeats: true) { _ in
            MainActor.assumeIsolated { AppHealthMonitor.shared.beat() }
        }
        timer.tolerance = 30
        RunLoop.main.add(timer, forMode: .common)
        heartbeat = timer

        MainThreadSampler.prepare()
        TrackLog.i(Self.category, "watching: \(Self.snapshot()) · binary \(MainThreadSampler.mainImageUUID() ?? "?")", about: nil)
        if UIApplication.shared.applicationState == .active { stallWatch.start() }
    }

    private func beat() {
        let onScreen = UIApplication.shared.applicationState == .active
        let playing = AppModel.current?.player.engine.isPlaying ?? false
        guard onScreen || playing else { return }
        TrackLog.d(Self.category, Self.snapshot(), about: nil)
        TrackLog.i(Self.category, Self.tallies(network: AppModel.current?.network.status), about: nil)
    }

    /// What has been counted so far: audio stalls and hiccups this session, requests each addon
    /// was sent today, and the connection. One line, so a log answers "how often" at a glance.
    nonisolated static func tallies(network: NetworkStatus?) -> String {
        "tallies: session \(DiagnosticCounters.shared.summary()) · addon requests today (UTC) "
            + "\(AddonUsageLedger.shared.summary()) · network \(network?.logDescription ?? "unknown")"
    }

    private func thermalChanged() {
        TrackLog.i(Self.category, "thermal state is now \(Self.thermalName(ProcessInfo.processInfo.thermalState)): \(Self.snapshot())", about: nil)
    }

    private func pressureChanged(_ event: DispatchSource.MemoryPressureEvent) {
        if event.contains(.critical) {
            memoryLow("memory pressure critical")
        } else if event.contains(.warning) {
            memoryLow("memory pressure warning")
        } else {
            TrackLog.i(Self.category, "memory pressure back to normal: \(Self.snapshot())", about: nil)
        }
    }

    private func memoryLow(_ what: String) {
        TrackLog.w(Self.category, "\(what): \(Self.snapshot()); Automix analysis paused for \(Int(Self.holdSeconds))s", about: nil)
        Self.analysisHold.value = true
        holdRelease?.cancel()
        holdRelease = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.holdSeconds))
            guard !Task.isCancelled else { return }
            Self.analysisHold.value = false
            TrackLog.i(Self.category, "Automix analysis resumes: \(Self.snapshot())", about: nil)
        }
    }

    // MARK: - Readings

    /// The footprint, the memory iOS will still grant, the thermal state and Low Power Mode.
    nonisolated static func snapshot() -> String {
        var parts: [String] = []
        if let footprint = footprintBytes() { parts.append("footprint \(megabytes(footprint))") }
        let available = os_proc_available_memory()
        if available > 0 { parts.append("available \(megabytes(UInt64(available)))") }
        parts.append("thermal \(thermalName(ProcessInfo.processInfo.thermalState))")
        if ProcessInfo.processInfo.isLowPowerModeEnabled { parts.append("low power") }
        return parts.joined(separator: ", ")
    }

    /// What iOS counts against the app's memory limit (the number jetsam compares).
    nonisolated static func footprintBytes() -> UInt64? { memoryInfo()?.phys_footprint }

    /// The highest the footprint has been since launch.
    nonisolated static func peakFootprintBytes() -> UInt64? {
        memoryInfo().map { UInt64(max(0, $0.ledger_phys_footprint_peak)) }
    }

    private nonisolated static func memoryInfo() -> task_vm_info_data_t? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        return result == KERN_SUCCESS ? info : nil
    }

    nonisolated static func megabytes(_ bytes: UInt64) -> String {
        "\(bytes / 1_048_576) MB"
    }

    nonisolated static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}

/// Notices the main thread not answering, from a queue of its own, while the app is on screen.
/// A ping is sent to the main queue every quarter second. One still unanswered after
/// ``sampleAfter`` gets the main thread's stack read (``MainThreadSampler``), up to three times
/// through the stall; after ``threshold`` the stall is logged as it runs, and when the main thread
/// answers, a stall of ``reportOver`` or more is logged with the distinct stacks seen, so a freeze
/// says where it was.
final class MainThreadStallWatch: @unchecked Sendable {
    static let threshold: TimeInterval = 2
    static let interval: TimeInterval = 0.25
    /// Into a stall, when the stack is read.
    static let sampleAfter: [TimeInterval] = [0.45, 1.5, 3.5]
    /// Stalls shorter than this pass unlogged: a hitch, not a freeze.
    static let reportOver: TimeInterval = 0.7
    /// Short stalls logged per run of the watch, so a bad screen can't flood the log.
    static let maxShortReports = 12

    private let queue = DispatchQueue(label: "com.music.bitchord.stall-watch", qos: .utility)
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    /// When the ping still waiting for the main thread was sent.
    private var pingSentAt: Date?
    private var reported = false
    /// Which run of the watch a ping belongs to, so a ping from before a restart changes nothing.
    private var generation = 0
    private var samplesTaken = 0
    private var stacks: [[UInt]] = []
    private var shortReports = 0

    func start() {
        lock.withLock {
            guard timer == nil else { return }
            generation += 1
            pingSentAt = nil
            reported = false
            samplesTaken = 0
            stacks = []
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now() + Self.interval, repeating: Self.interval, leeway: .milliseconds(50))
            source.setEventHandler { [weak self] in self?.tick() }
            source.activate()
            timer = source
        }
    }

    func stop() {
        lock.withLock {
            timer?.cancel()
            timer = nil
            pingSentAt = nil
            reported = false
            samplesTaken = 0
            stacks = []
        }
    }

    private func tick() {
        let now = Date()
        let (stalledSince, ping, generation, sample) = lock.withLock { () -> (Date?, Bool, Int, Bool) in
            guard timer != nil else { return (nil, false, self.generation, false) }
            if let sent = pingSentAt {
                let waited = now.timeIntervalSince(sent)
                var sample = false
                if samplesTaken < Self.sampleAfter.count, waited >= Self.sampleAfter[samplesTaken] {
                    samplesTaken += 1
                    sample = true
                }
                if !reported, waited >= Self.threshold {
                    reported = true
                    return (sent, false, self.generation, sample)
                }
                return (nil, false, self.generation, sample)
            }
            pingSentAt = now
            return (nil, true, self.generation, false)
        }
        // Outside the lock: the main thread takes it to answer, and it is suspended for the read.
        if sample, let frames = MainThreadSampler.capture() {
            lock.withLock {
                if generation == self.generation, pingSentAt != nil, !stacks.contains(frames) { stacks.append(frames) }
            }
        }
        if let stalledSince {
            let seconds = String(format: "%.1f", now.timeIntervalSince(stalledSince))
            TrackLog.w(AppHealthMonitor.category, "the main thread hasn't answered for \(seconds)s: \(AppHealthMonitor.snapshot())", about: nil)
        }
        if ping {
            DispatchQueue.main.async { [weak self] in self?.answered(generation) }
        }
    }

    private func answered(_ generation: Int) {
        let now = Date()
        let finished = lock.withLock { () -> (seconds: TimeInterval, wasReported: Bool, stacks: [[UInt]])? in
            guard generation == self.generation, let sent = pingSentAt else { return nil }
            let result = (now.timeIntervalSince(sent), reported, stacks)
            pingSentAt = nil
            reported = false
            samplesTaken = 0
            stacks = []
            guard result.0 >= Self.reportOver else { return nil }
            if !result.1 {
                guard shortReports < Self.maxShortReports else { return nil }
                shortReports += 1
            }
            return result
        }
        guard let finished else { return }
        let seconds = String(format: "%.1f", finished.seconds)
        let headline = finished.wasReported ? "the main thread answered again after \(seconds)s"
                                            : "the main thread was busy for \(seconds)s"
        guard !finished.stacks.isEmpty else {
            TrackLog.w(AppHealthMonitor.category, headline, about: nil)
            return
        }
        // Symbols are looked up here, on the main thread, now that it is free again: off the hot path.
        let described = finished.stacks.enumerated().map { index, frames in
            "stack \(index + 1) of \(finished.stacks.count):\n" + MainThreadSampler.describe(frames).joined(separator: "\n")
        }
        TrackLog.w(AppHealthMonitor.category, headline + "\n" + described.joined(separator: "\n"), about: nil)
    }
}

/// MetricKit's reports, written to the log as they arrive.
final class MetricReceiver: NSObject, MXMetricManagerSubscriber {
    /// Frames of a reported call stack worth a line each; the rest is the run loop and `main`.
    static let maxFrames = 24

    func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads { Self.log(payload) }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads { Self.log(payload) }
    }

    static func log(_ payload: MXMetricPayload) {
        let span = "\(stamp(payload.timeStampBegin)) to \(stamp(payload.timeStampEnd))"
        if let exits = payload.applicationExitMetrics {
            let screen = exits.foregroundExitData
            var onScreen: [String] = []
            onScreen.append("normal \(screen.cumulativeNormalAppExitCount)")
            onScreen.append("memory limit \(screen.cumulativeMemoryResourceLimitExitCount)")
            onScreen.append("watchdog \(screen.cumulativeAppWatchdogExitCount)")
            onScreen.append("bad access \(screen.cumulativeBadAccessExitCount)")
            onScreen.append("illegal instruction \(screen.cumulativeIllegalInstructionExitCount)")
            onScreen.append("abnormal \(screen.cumulativeAbnormalExitCount)")
            let back = exits.backgroundExitData
            var background: [String] = []
            background.append("normal \(back.cumulativeNormalAppExitCount)")
            background.append("memory limit \(back.cumulativeMemoryResourceLimitExitCount)")
            background.append("memory pressure \(back.cumulativeMemoryPressureExitCount)")
            background.append("CPU limit \(back.cumulativeCPUResourceLimitExitCount)")
            background.append("watchdog \(back.cumulativeAppWatchdogExitCount)")
            background.append("bad access \(back.cumulativeBadAccessExitCount)")
            background.append("illegal instruction \(back.cumulativeIllegalInstructionExitCount)")
            background.append("abnormal \(back.cumulativeAbnormalExitCount)")
            background.append("locked file \(back.cumulativeSuspendedWithLockedFileExitCount)")
            background.append("task timeout \(back.cumulativeBackgroundTaskAssertionTimeoutExitCount)")
            TrackLog.i(AppHealthMonitor.category, "exits \(span): on screen \(onScreen.joined(separator: ", ")); in background \(background.joined(separator: ", "))", about: nil)
        }
        if let memory = payload.memoryMetrics {
            let peak = Int(memory.peakMemoryUsage.converted(to: .megabytes).value)
            TrackLog.i(AppHealthMonitor.category, "memory \(span): peak \(peak) MB", about: nil)
        }
        if let cpu = payload.cpuMetrics {
            let seconds = Int(cpu.cumulativeCPUTime.converted(to: .seconds).value)
            TrackLog.i(AppHealthMonitor.category, "CPU \(span): \(seconds)s in all", about: nil)
        }
    }

    static func log(_ payload: MXDiagnosticPayload) {
        let when = stamp(payload.timeStampEnd)
        for crash in payload.crashDiagnostics ?? [] {
            var parts: [String] = []
            if let type = crash.exceptionType { parts.append("exception type \(type)") }
            if let code = crash.exceptionCode { parts.append("code \(code)") }
            if let signal = crash.signal { parts.append("signal \(signal)") }
            if let reason = crash.terminationReason { parts.append("termination \(reason)") }
            if let region = crash.virtualMemoryRegionInfo { parts.append("memory region \(region)") }
            if let reason = crash.exceptionReason {
                parts.append("\(reason.exceptionName) \(reason.className): \(reason.composedMessage)")
            }
            parts.append("build \(crash.metaData.applicationBuildVersion)")
            TrackLog.e(AppHealthMonitor.category, "crash in an earlier run (by \(when)): \(parts.joined(separator: ", "))\n\(frames(of: crash.callStackTree))", about: nil)
        }
        for hang in payload.hangDiagnostics ?? [] {
            let seconds = String(format: "%.1f", hang.hangDuration.converted(to: .seconds).value)
            TrackLog.w(AppHealthMonitor.category, "hang in an earlier run (by \(when)): \(seconds)s without answering\n\(frames(of: hang.callStackTree))", about: nil)
        }
        for cpu in payload.cpuExceptionDiagnostics ?? [] {
            let used = Int(cpu.totalCPUTime.converted(to: .seconds).value)
            let over = Int(cpu.totalSampledTime.converted(to: .seconds).value)
            TrackLog.w(AppHealthMonitor.category, "CPU limit in an earlier run (by \(when)): \(used)s of CPU in \(over)s\n\(frames(of: cpu.callStackTree))", about: nil)
        }
        for disk in payload.diskWriteExceptionDiagnostics ?? [] {
            let written = Int(disk.totalWritesCaused.converted(to: .megabytes).value)
            TrackLog.w(AppHealthMonitor.category, "disk-write limit in an earlier run (by \(when)): \(written) MB\n\(frames(of: disk.callStackTree))", about: nil)
        }
    }

    /// The reported thread's frames, innermost first, as `binary +offset`: enough to tell the app
    /// from a system framework from ONNX Runtime, and to symbolicate against the build's dSYM.
    static func frames(of tree: MXCallStackTree) -> String {
        guard let root = try? JSONSerialization.jsonObject(with: tree.jsonRepresentation()) as? [String: Any],
              let stacks = root["callStacks"] as? [[String: Any]], !stacks.isEmpty
        else { return "  (no call stack)" }
        let stack = stacks.first { ($0["threadAttributed"] as? Bool) == true } ?? stacks[0]
        var frame = (stack["callStackRootFrames"] as? [[String: Any]])?.first
        var lines: [String] = []
        while let current = frame, lines.count < maxFrames {
            let binary = current["binaryName"] as? String ?? "?"
            let offset = (current["offsetIntoBinaryTextSegment"] as? NSNumber)?.int64Value ?? -1
            lines.append("  \(binary) +\(offset)")
            frame = (current["subFrames"] as? [[String: Any]])?.first
        }
        return lines.isEmpty ? "  (no call stack)" : lines.joined(separator: "\n")
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
