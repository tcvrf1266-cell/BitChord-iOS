import Foundation
import Observation
import BitChordCore

// Ports the per-network quality ceiling: AppSettings.effectiveAudioQuality + meteredConnection and
// SourceResolver.requestForNow, as one value the player's threads can read without the main actor.

/// The streaming ceiling in force right now: the Wi-Fi one or the cellular one, depending on the
/// connection in hand.
///
/// ``AppSettings`` owns the two settings and is main-actor isolated; the resolver, the read-ahead
/// and ``QualityUpgrade`` ask "what do I request *now*" from loading threads, on every track. This
/// holds a thread-safe copy of the two ceilings (kept in step with ``follow(_:)``) and reads the
/// connection from a ``NetworkStatusProviding`` (Core's ``NetworkMonitor`` in the app) at the moment
/// of asking — never from what was chosen an hour ago on a different network.
///
/// Metered, not literally cellular: a personal hotspot is Wi-Fi that costs money, and Low Data Mode
/// is the user saying so about any network (``NetworkStatus/isMetered``). Offline counts as Wi-Fi,
/// as it does in ``AppSettings/effectiveAudioQuality(for:)``.
///
/// With "Low" on cellular, the request is YouTube-only and capped at 64 kbps, which is what the
/// stats line then measures ("… · 48 kbps" to "… · 64 kbps" depending on the rung YouTube offers).
///
/// With "Adapt to the connection" on, the ceiling chosen for the network is lowered while the
/// connection measures too slow for it (see ``AdaptiveQuality``), and back once it isn't: a new
/// stream starts on what the connection carries, rather than stalling on a lossless copy it can't.
public final class PlaybackQualityCeiling: Observable, @unchecked Sendable {
    private let network: NetworkStatusProviding
    private let lock = NSLock()
    private var wifi: AudioQuality
    private var cellular: AudioQuality
    private var directSource: DirectSourceStream
    private var inParty = false
    private let registrar = ObservationRegistrar()
    private let speed: ConnectionSpeed
    private let radioTechnology: @Sendable () -> String?
    private var adaptive: Bool
    /// The adaptive limit as last measured, on which kind of connection and when: where the next
    /// reading climbs from, and what stands while nothing new is measured.
    private var standing: (cap: AudioQuality, cellular: Bool, measuredAt: Date)?
    /// The ceiling observers last heard of.
    private var announced: AudioQuality?
    private var speedToken: UUID?

    /// - Parameters:
    ///   - network: the live connection.
    ///   - wifi, cellular: the starting ceilings; ``follow(_:)`` keeps them in step with settings.
    ///   - directSource: the starting "Direct source stream" choice, likewise followed.
    ///   - adaptive: whether the ceiling follows the measured connection (``AdaptiveQuality``),
    ///     likewise followed.
    ///   - speed: where the measurements come from.
    ///   - radioTechnology: the cellular radio the phone is on, by CoreTelephony's name, for
    ///     mobile data with nothing measured yet.
    public init(network: NetworkStatusProviding, wifi: AudioQuality = .lossless, cellular: AudioQuality = .lossless,
                directSource: DirectSourceStream = .off, adaptive: Bool = false, speed: ConnectionSpeed = .shared,
                radioTechnology: @escaping @Sendable () -> String? = { nil }) {
        self.network = network
        self.wifi = wifi
        self.cellular = cellular
        self.directSource = directSource
        self.adaptive = adaptive
        self.speed = speed
        self.radioTechnology = radioTechnology
        speedToken = speed.observe { [weak self] in self?.reconsider() }
        announced = currentQuality()
    }

    deinit {
        if let speedToken { speed.stopObserving(speedToken) }
    }

    /// A ceiling that tracks `settings` for as long as it lives.
    @MainActor
    public convenience init(settings: AppSettings, network: NetworkStatusProviding,
                            radioTechnology: @escaping @Sendable () -> String? = { nil }) {
        self.init(network: network, wifi: settings.audioQualityWifi, cellular: settings.audioQualityCellular,
                  directSource: settings.directSourceStream, adaptive: settings.adaptiveQuality,
                  radioTechnology: radioTechnology)
        follow(settings)
    }

    /// The connection as it stands.
    public var networkStatus: NetworkStatus { network.status }

    /// The connection now, then every change to it: the half of ``effectiveQuality`` its
    /// observation doesn't cover for every provider.
    public func networkUpdates() -> AsyncStream<NetworkStatus> { network.statusUpdates() }

    /// The ceiling for a stream started now. Observable for the two settings; the connection half
    /// is read live (observe the monitor itself for connection changes).
    public var effectiveQuality: AudioQuality {
        registrar.access(self, keyPath: \.effectiveQuality)
        return currentQuality()
    }

    /// The quality chosen for the connection in hand, before any adaptive limit.
    public var chosenQuality: AudioQuality {
        Self.quality(on: network.status, wifi: lock.withLock { wifi }, cellular: lock.withLock { cellular })
    }

    /// The speed measured lately on the kind of connection in hand, whatever the adaptive setting.
    public var measuredKbps: Double? {
        guard let interface = network.status.interface else { return nil }
        return speed.estimateKbps(cellular: interface == .cellular)
    }

    /// Calls `onSample` (on any thread) whenever a new speed sample is taken.
    public func observeSpeed(_ onSample: @escaping @Sendable () -> Void) -> UUID { speed.observe(onSample) }

    /// What the adaptive limit stands on right now (nil speed and cap with the setting off).
    public var adaptiveReading: AdaptiveQualityReading {
        let status = network.status
        guard lock.withLock({ adaptive }), let interface = status.interface else { return AdaptiveQualityReading(kbps: nil, cap: nil) }
        return AdaptiveQualityReading(kbps: speed.estimateKbps(cellular: interface == .cellular), cap: adaptiveCap(on: status))
    }

    private func currentQuality() -> AudioQuality {
        let status = network.status
        let chosen = Self.quality(on: status, wifi: lock.withLock { wifi }, cellular: lock.withLock { cellular })
        guard let cap = adaptiveCap(on: status) else { return chosen }
        return AdaptiveQuality.lower(chosen, cap)
    }

    /// How long a measured limit stands once nothing new is measured. Holding the lossless sources
    /// off stops the transfers that would measure the connection again, so without a hold the limit
    /// would lift a minute and a half later and a slow link be retried every few tracks; with it,
    /// it is retried every few minutes, which still finds a link that got better.
    public static let holdUnmeasured: TimeInterval = 300

    /// The adaptive limit on `status`, moved on from the standing one: nil with the setting off,
    /// offline, and with nothing measured lately and no radio to go by.
    private func adaptiveCap(on status: NetworkStatus, now: Date = Date()) -> AudioQuality? {
        guard lock.withLock({ adaptive }), let interface = status.interface else { return nil }
        let cellular = interface == .cellular
        let measured = speed.estimateKbps(cellular: cellular, now: now)
        let prior = measured == nil && cellular ? AdaptiveQuality.cap(forRadio: radioTechnology()) : nil
        return lock.withLock {
            // Measured on this kind of connection, and lately: another network's limit says nothing.
            let held = standing.flatMap { $0.cellular == cellular && now.timeIntervalSince($0.measuredAt) < Self.holdUnmeasured ? $0.cap : nil }
            if let measured {
                let cap = AdaptiveQuality.cap(forKbps: measured, current: held)
                standing = (cap, cellular, now)
                return cap
            }
            guard let held else {
                standing = nil
                return prior
            }
            return prior.map { AdaptiveQuality.lower(held, $0) } ?? held
        }
    }

    /// After a measurement: observers hear of it only when it moves the ceiling.
    private func reconsider() {
        let quality = currentQuality()
        let previous: AudioQuality? = lock.withLock {
            defer { announced = quality }
            return announced
        }
        guard let previous, previous != quality else { return }
        let kbps = network.status.interface.flatMap { speed.estimateKbps(cellular: $0 == .cellular) }
        TrackLog.d("PlaybackPolicy", "streaming ceiling now \(quality.rawValue.lowercased()): the connection measures "
            + (kbps.map { "\(Int($0)) kbps" } ?? "nothing yet"), about: nil)
        onMainThread { [self] in registrar.withMutation(of: self, keyPath: \.effectiveQuality) {} }
    }

    /// Whether the cellular ceiling is the one in force.
    public var isCellularCeilingActive: Bool { network.status.isMetered == true }

    /// What to ask the resolver for, for a stream started now (Android `SourceResolver.requestForNow`):
    /// Lossless → the lossless tier from every source; High → best lossy, addons included; Medium →
    /// YouTube's best; Low → YouTube capped at 64 kbps.
    ///
    /// High because the connection measures too slow for the quality chosen (``AdaptiveQuality``)
    /// leaves the addons out: a weak link gets the quickest start, not one more server to wait on.
    ///
    /// "Direct source stream" rides along: Always waits for the ranked sources
    /// (``StreamRequest/waitsForSources``), Queue only reads ahead from them
    /// (``StreamRequest/readsAheadFromSources``). Neither during a Listen Together party (Android's
    /// `DirectSourceGate.isActive`): a party seeks every member to the host's position and expects
    /// the track to be there, and a start held for the sources would leave this phone behind.
    public var currentRequest: StreamRequest {
        // Typed and `self.`-qualified: Swift 6.2 (Xcode 26) reads the bare names as the locals being declared.
        let (directSource, inParty): (DirectSourceStream, Bool) = lock.withLock { (self.directSource, self.inParty) }
        let quality = effectiveQuality
        var request = StreamRequest.playback(quality, directSource: inParty ? .off : directSource)
        if quality == .high, chosenQuality == .lossless { request.permittedSources.remove(.addon) }
        return request
    }

    /// Whether this device is in a Listen Together party; the app keeps it in step.
    public func setInParty(_ inParty: Bool) {
        lock.withLock { self.inParty = inParty }
    }

    /// The ceiling on `status` given the two settings — the rule itself, for callers holding their
    /// own values.
    public static func quality(on status: NetworkStatus, wifi: AudioQuality, cellular: AudioQuality) -> AudioQuality {
        status.isMetered == true ? cellular : wifi
    }

    /// Turns following the measured connection on or off.
    public func setAdaptive(_ on: Bool) {
        let changed: Bool = lock.withLock {
            guard adaptive != on else { return false }
            adaptive = on
            standing = nil
            return true
        }
        if changed {
            onMainThread { [self] in registrar.withMutation(of: self, keyPath: \.effectiveQuality) {} }
        }
    }

    /// Replaces both ceilings.
    public func setCeilings(wifi: AudioQuality, cellular: AudioQuality) {
        let changed: Bool = lock.withLock {
            guard self.wifi != wifi || self.cellular != cellular else { return false }
            self.wifi = wifi
            self.cellular = cellular
            return true
        }
        if changed {
            onMainThread { [self] in registrar.withMutation(of: self, keyPath: \.effectiveQuality) {} }
        }
    }

    /// Keeps the ceilings and the direct-source choice in step with `settings` from now on
    /// (re-reading after every change to any of them). Holds the ceiling weakly.
    @MainActor
    public func follow(_ settings: AppSettings) {
        withObservationTracking {
            setCeilings(wifi: settings.audioQualityWifi, cellular: settings.audioQualityCellular)
            lock.withLock { directSource = settings.directSourceStream }
            setAdaptive(settings.adaptiveQuality)
        } onChange: { [weak self, weak settings] in
            // onChange fires before the new value is stored; read it once the write has landed.
            Task { @MainActor in
                guard let self, let settings else { return }
                self.follow(settings)
            }
        }
    }
}
