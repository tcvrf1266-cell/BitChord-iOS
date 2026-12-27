import Foundation

/// How hard Automix's analysis may work: a level the listener fixed, or one chosen afresh for
/// every analysis pass by ``AutomixAutoBudget``.
public enum AutomixBudgetSetting: Sendable, Equatable {
    case fixed(AutomixAnalysisBudget)
    case automatic
}

/// What the phone is doing, as the automatic budget reads it.
public struct AutomixDeviceConditions: Sendable, Equatable {
    public var thermal: ProcessInfo.ThermalState
    public var lowPowerMode: Bool
    /// The charge, 0...1; nil when the system doesn't say (the simulator, a Mac).
    public var batteryLevel: Double?
    /// Plugged in, charging or full.
    public var charging: Bool
    public var processorCount: Int

    public init(
        thermal: ProcessInfo.ThermalState = .nominal,
        lowPowerMode: Bool = false,
        batteryLevel: Double? = nil,
        charging: Bool = false,
        processorCount: Int = 6
    ) {
        self.thermal = thermal
        self.lowPowerMode = lowPowerMode
        self.batteryLevel = batteryLevel
        self.charging = charging
        self.processorCount = processorCount
    }

    /// Temperature, Low Power Mode and cores as the system reports them now. The battery is the
    /// app's to add: only UIKit can read it.
    public static func current(batteryLevel: Double? = nil, charging: Bool = false) -> AutomixDeviceConditions {
        let info = ProcessInfo.processInfo
        return AutomixDeviceConditions(
            thermal: info.thermalState,
            lowPowerMode: info.isLowPowerModeEnabled,
            batteryLevel: batteryLevel,
            charging: charging,
            processorCount: info.activeProcessorCount
        )
    }
}

/// One analysis pass about to run, as the automatic budget weighs it.
public struct AutomixAnalysisJob: Sendable, Equatable {
    public enum Pass: String, Sendable, CaseIterable {
        /// The beat grid over the opening window, while the rest of the file downloads.
        case head
        /// The whole file: the energy curve end to end, the models over both ends.
        case whole
    }

    public var pass: Pass
    public var trackSeconds: Double
    /// This pass's share of the time left before the transition it is for; nil when nothing says
    /// when that is.
    public var secondsAvailable: Double?

    public init(pass: Pass, trackSeconds: Double, secondsAvailable: Double?) {
        self.pass = pass
        self.trackSeconds = trackSeconds
        self.secondsAvailable = secondsAvailable
    }
}

extension AutomixAnalysisBudget {
    /// Lightest first: the order the automatic budget tries the levels in.
    var rank: Int {
        switch self {
        case .efficient: return 0
        case .balanced: return 1
        case .performance: return 2
        }
    }

    /// Each level's time against efficient's, for a level this phone hasn't run yet. Not a third
    /// at four threads: only the models spread over the threads, the decode and the DSP don't.
    var relativeTime: Double {
        switch self {
        case .efficient: return 1
        case .balanced: return 0.65
        case .performance: return 0.5
        }
    }
}

/// How long analysis passes take on this phone, learned from the passes it has run, so the
/// automatic budget plans with this hardware's speed rather than a guess.
public final class AutomixAnalysisPace: @unchecked Sendable {
    /// Seconds a pass takes at the efficient level before any has been timed (for a four-minute
    /// track). Pessimistic on purpose: overestimating costs a little warmth once, underestimating
    /// costs a mix.
    static func priorSeconds(_ pass: AutomixAnalysisJob.Pass) -> Double {
        switch pass {
        case .head: return 4
        case .whole: return 12
        }
    }

    /// How far each new timing moves the estimate: enough to follow a phone that warmed up, not so
    /// much that one pass stalled by a phone call rewrites it.
    static let weight = 0.3

    private struct Key: Hashable {
        let pass: AutomixAnalysisJob.Pass
        let budget: AutomixAnalysisBudget
    }

    private let lock = NSLock()
    /// Seconds per pass, per pass and level, scaled to a four-minute track.
    private var measured: [Key: Double] = [:]

    public init() {}

    /// How much longer a whole pass takes on a longer track: the decode and the energy curve read
    /// all of it, the models only its two ends. 1 at four minutes; a head pass reads the same
    /// window whatever the length.
    static func lengthFactor(_ pass: AutomixAnalysisJob.Pass, trackSeconds: Double) -> Double {
        guard pass == .whole, trackSeconds.isFinite, trackSeconds > 0 else { return 1 }
        return 0.6 + 0.4 * min(trackSeconds, 1_200) / 240
    }

    /// Records a finished pass. Only passes that produced a result belong here: one that gave up
    /// early says nothing about how long the work takes.
    public func record(_ pass: AutomixAnalysisJob.Pass, trackSeconds: Double, budget: AutomixAnalysisBudget, seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        let sample = min(seconds, 300) / Self.lengthFactor(pass, trackSeconds: trackSeconds)
        let key = Key(pass: pass, budget: budget)
        lock.withLock {
            measured[key] = measured[key].map { $0 + Self.weight * (sample - $0) } ?? sample
        }
    }

    /// What this phone has measured for `pass` at `budget`, scaled to a four-minute track; nil
    /// until a pass has run there.
    func measuredSeconds(_ pass: AutomixAnalysisJob.Pass, budget: AutomixAnalysisBudget) -> Double? {
        lock.withLock { measured[Key(pass: pass, budget: budget)] }
    }

    /// How long `pass` should take at `budget`: what it took here before, else what the nearest
    /// level took scaled to this one, else the prior.
    public func estimate(_ pass: AutomixAnalysisJob.Pass, trackSeconds: Double, budget: AutomixAnalysisBudget) -> Double {
        let base = lock.withLock { () -> Double in
            if let own = measured[Key(pass: pass, budget: budget)] { return own }
            let nearest = AutomixAnalysisBudget.allCases
                .filter { $0 != budget }
                .sorted { abs($0.rank - budget.rank) < abs($1.rank - budget.rank) }
            for other in nearest {
                if let seen = measured[Key(pass: pass, budget: other)] {
                    return seen * budget.relativeTime / other.relativeTime
                }
            }
            return Self.priorSeconds(pass) * budget.relativeTime
        }
        return base * Self.lengthFactor(pass, trackSeconds: trackSeconds)
    }
}

/// The automatic Automix performance mode: for each analysis pass, the lightest level that still
/// lands before the transition it is for, within what the phone should give right now.
///
/// A long song leaves minutes for its analysis, so one thread at low priority does it with the
/// least heat and battery; a short one, or a skip to near the end, needs the result in seconds,
/// so more threads at a higher priority. A hot phone, Low Power Mode, a low battery or few cores
/// cap how far it goes: a mix that falls back to the plain crossfade costs less than a hot phone.
public enum AutomixAutoBudget {
    /// The earliest a smart transition starts before the outgoing track's end: the widest overlap
    /// plus the most music the policy may skip before it. Analysis that lands later is late for
    /// any plan.
    public static let transitionLead = TransitionPlanner.maxOverlapSeconds + TransitionPolicy.maxDiscardedMusicSeconds

    /// Room planned on top of the estimate: a pass that lands just after the transition began is
    /// worth nothing, so the estimate is planned against with half again and a few seconds spare.
    static let safetyFactor = 1.5
    static let safetySeconds = 3.0
    /// At or below this charge, unplugged, the battery comes first.
    static let lowBattery = 0.2
    /// With fewer cores, four inference threads would leave none for decoding and the interface.
    static let coresForPerformance = 6

    public struct Choice: Sendable, Equatable {
        public var budget: AutomixAnalysisBudget
        /// The seconds the pass is expected to take at that level.
        public var estimate: Double
        /// Why, for the log.
        public var reason: String
    }

    /// Seconds until the transition out of a track at `position` of `duration` could begin; nil
    /// when the length isn't known.
    public static func secondsUntilTransition(position: TimeInterval, duration: TimeInterval) -> TimeInterval? {
        guard duration.isFinite, duration > 0, position.isFinite else { return nil }
        return max(0, duration - max(0, position) - transitionLead)
    }

    /// The most the phone should give analysis right now, and why when that is less than all.
    static func ceiling(_ conditions: AutomixDeviceConditions) -> (budget: AutomixAnalysisBudget, limit: String?) {
        switch conditions.thermal {
        case .serious, .critical: return (.efficient, "phone hot")
        case .fair: return (.balanced, "phone warm")
        default: break
        }
        if conditions.lowPowerMode { return (.balanced, "Low Power Mode") }
        if let level = conditions.batteryLevel, level <= lowBattery, !conditions.charging {
            return (.balanced, "battery \(Int((level * 100).rounded()))%")
        }
        if conditions.processorCount < coresForPerformance {
            return (.balanced, "\(conditions.processorCount) cores")
        }
        return (.performance, nil)
    }

    /// The lightest level that finishes `job` in the time it has, within the ceiling; the ceiling
    /// itself when none does. With no deadline known, balanced (or less, if capped): what the app
    /// used before there was a choice.
    public static func choose(for job: AutomixAnalysisJob, conditions: AutomixDeviceConditions, pace: AutomixAnalysisPace) -> Choice {
        let (top, limit) = ceiling(conditions)
        let capped = limit.map { ", capped by \($0)" } ?? ""
        func estimate(_ level: AutomixAnalysisBudget) -> Double {
            pace.estimate(job.pass, trackSeconds: job.trackSeconds, budget: level)
        }
        guard let available = job.secondsAvailable else {
            let level = top.rank < AutomixAnalysisBudget.balanced.rank ? top : .balanced
            return Choice(budget: level, estimate: estimate(level), reason: "no transition time known\(capped)")
        }
        let levels = AutomixAnalysisBudget.allCases.filter { $0.rank <= top.rank }.sorted { $0.rank < $1.rank }
        for level in levels {
            let expected = estimate(level)
            if expected * safetyFactor + safetySeconds <= available {
                return Choice(budget: level, estimate: expected,
                              reason: "~\(Self.seconds(expected)) needed, \(Self.seconds(available)) available\(capped)")
            }
        }
        let expected = estimate(top)
        return Choice(budget: top, estimate: expected,
                      reason: "short of time: ~\(Self.seconds(expected)) needed, \(Self.seconds(available)) available\(capped)")
    }

    private static func seconds(_ value: Double) -> String {
        String(format: "%.1fs", value)
    }
}

/// The level the pass in flight runs at, read by the model sessions and the work queue. Set once
/// per pass, so a model session isn't reopened with another thread count halfway through a track.
final class AutomixActiveBudget: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: AutomixAnalysisBudget

    init(_ value: AutomixAnalysisBudget) { stored = value }

    var value: AutomixAnalysisBudget {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
