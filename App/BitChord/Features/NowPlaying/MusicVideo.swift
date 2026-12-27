@preconcurrency import AVFoundation
import BitChordCore
import StreamResolution
import SwiftUI
import UIKit

// Ports Android 1.10's music video picture (ui/player/MusicVideoPlayer.kt, InnerTubeXResolver's
// `extractVideo`): when the playing track is a music-video upload, its picture plays over the
// sleeve, silent, held to the audio the player is already playing — as the web player's videoDeck
// does. The audio is never touched: Automix, the equalizer and gapless all keep working, and a
// picture that fails to load simply leaves the cover up.

// MARK: - The overlay

/// The playing music video's picture, or nothing. Laid over the sleeve or the banner, and filled
/// and clipped by whatever lays it out.
struct MusicVideoOverlay: View {
    /// Fill the box (the edge-to-edge banner) rather than fit inside it (the square sleeve).
    var fill = false

    @Environment(AppModel.self) private var app
    @State private var stream: ResolvedYouTubeStream?
    @State private var ready = false

    var body: some View {
        let song = app.player.currentSong
        // "Audio first" on a weak connection: no picture until the connection recovers.
        let quality = app.extrasHeldForAudio ? .off : app.settings.musicVideoQuality
        ZStack {
            if let stream {
                // Letterboxed on black in the sleeve, so the cover doesn't show around the edges.
                Color.black
                MusicVideoPlayerView(
                    stream: stream,
                    gravity: fill ? .resizeAspectFill : .resizeAspect,
                    active: app.isInForeground,
                    player: app.player,
                    lead: { [delay = app.lyricsDelay, player = app.player] in
                        player.currentSong.map { delay.leadOverYouTube(videoId: $0.videoId) } ?? 0
                    },
                    onReady: { ready = $0 }
                )
            }
        }
        .opacity(ready ? 1 : 0)
        .animation(.easeOut(duration: 0.35), value: ready)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: "\(song?.videoId ?? "")|\(song?.isVideo == true)|\(quality.rawValue)") {
            ready = false
            stream = nil
            guard let song, song.isVideo, song.localUri == nil,
                  let maxHeight = quality.maxHeight(metered: app.network.status.isMetered ?? false) else { return }
            let found = await app.streamResolver.resolveVideo(song.videoId, maxHeight: maxHeight)
            guard !Task.isCancelled else { return }
            stream = found
        }
    }
}

// MARK: - The player

private struct MusicVideoPlayerView: UIViewRepresentable {
    let stream: ResolvedYouTubeStream
    let gravity: AVLayerVideoGravity
    let active: Bool
    let player: PlayerController
    let lead: @MainActor () -> TimeInterval
    let onReady: (Bool) -> Void

    func makeUIView(context: Context) -> MusicVideoUIView {
        MusicVideoUIView()
    }

    func updateUIView(_ view: MusicVideoUIView, context: Context) {
        view.playerLayer.videoGravity = gravity
        view.onReady = onReady
        view.audio = player
        view.lead = lead
        view.active = active
        view.mount(stream)
    }

    static func dismantleUIView(_ view: MusicVideoUIView, coordinator: ()) {
        view.tearDown()
    }
}

/// A silent AVPlayer kept on the audio's clock: it plays and pauses with the track, and is seeked
/// back whenever it drifts. The audio position only moves four times a second, so between moves it
/// is carried forward by the time since the last one.
final class MusicVideoUIView: UIView {
    let playerLayer = AVPlayerLayer()
    var onReady: (Bool) -> Void = { _ in }
    weak var audio: PlayerController?
    /// How far the sound runs ahead of the picture's own: another copy of it may start elsewhere
    /// ("Upgrade quality" on a video).
    var lead: @MainActor () -> TimeInterval = { 0 }
    var active = true

    private var player: AVPlayer?
    private var loader: MusicVideoLoader?
    private var mountedURL: URL?
    private var link: CADisplayLink?
    private var readyObservation: NSKeyValueObservation?
    private var seeking = false
    private var lastSeek = Date.distantPast
    /// The last audio position read and when it was read, to carry it forward.
    private var anchor: (position: TimeInterval, at: CFTimeInterval)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.addSublayer(playerLayer)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Without actions, so a resize mid-animation doesn't trail the box (see PlayerCanvasUIView).
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    func mount(_ stream: ResolvedYouTubeStream) {
        guard stream.url != mountedURL else { return }
        tearDown()
        mountedURL = stream.url
        let loader = MusicVideoLoader(stream: stream)
        let asset = AVURLAsset(url: loader.assetURL)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 8
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        // The picture stays in the app: an AirPlay route is the song's.
        player.allowsExternalPlayback = false
        player.automaticallyWaitsToMinimizeStalling = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        playerLayer.player = player
        self.player = player
        self.loader = loader
        readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            let ready = layer.isReadyForDisplay
            Task { @MainActor in self?.onReady(ready) }
        }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 12, preferred: 10)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func tearDown() {
        link?.invalidate()
        link = nil
        readyObservation = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        playerLayer.player = nil
        player = nil
        loader?.cancelAll()
        loader = nil
        mountedURL = nil
        anchor = nil
        seeking = false
        onReady(false)
    }

    @objc private func tick() {
        guard let player, let audio, let item = player.currentItem, item.status == .readyToPlay else { return }
        let playing = audio.isPlaying && active
        let now = CACurrentMediaTime()
        let read = max(audio.position - lead(), 0)
        if anchor?.position != read { anchor = (read, now) }
        let target = (anchor?.position ?? read) + (playing ? now - (anchor?.at ?? now) : 0)

        if playing {
            if player.timeControlStatus == .paused { player.play() }
        } else if player.timeControlStatus != .paused {
            player.pause()
        }

        let duration = item.duration.seconds
        // Past the picture's end (a longer audio cut): leave it on its last frame.
        if duration.isFinite, duration > 0, target >= duration - 0.1 { return }
        let have = player.currentTime().seconds
        guard have.isFinite, !seeking else { return }
        let drift = have - target
        let tolerance = playing ? 0.3 : 0.12
        guard abs(drift) > tolerance, Date().timeIntervalSince(lastSeek) > 1 else { return }
        seeking = true
        lastSeek = Date()
        // A little ahead while playing: the seek itself takes a moment to land.
        let lead = playing ? 0.12 : 0
        let time = CMTime(seconds: max(0, target + lead), preferredTimescale: 600)
        let slack = CMTime(seconds: 0.1, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: slack, toleranceAfter: slack) { [weak self] _ in
            Task { @MainActor in self?.seeking = false }
        }
    }
}

// MARK: - Bytes

/// Serves a googlevideo video-only stream to AVFoundation in ranges it will accept.
///
/// googlevideo refuses ranges much over a megabyte (``StreamResolver/rangeBytes(for:)``), and
/// AVFoundation asks for the whole file at once; so every request AVFoundation makes is answered a
/// megabyte at a time, with the headers the URL was minted for. The first range has its declared
/// durations zeroed (``YouTubeMP4InitSegment``), the same fix the audio needs, or AVFoundation
/// reads twice the length.
final class MusicVideoLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let scheme = "bitchord-video"

    let queue = DispatchQueue(label: "com.music.bitchord.music-video", qos: .userInitiated)
    private let source: URL
    private let headers: [String: String]
    private let chunk: Int64
    /// MP4 for a picture, M4A for the audio a Replay year clip plays through this same loader.
    private let contentType: String
    private let lock = NSLock()
    private var knownLength: Int64?
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(stream: ResolvedYouTubeStream) {
        source = stream.url
        headers = stream.mediaHeaders
        knownLength = stream.contentLength
        chunk = min(StreamResolver.rangeBytes(for: stream.url), 1024 * 1024)
        contentType = stream.mimeType.hasPrefix("audio") ? AVFileType.m4a.rawValue : AVFileType.mp4.rawValue
    }

    /// What AVURLAsset is handed: a scheme only this delegate answers.
    var assetURL: URL {
        URL(string: "\(Self.scheme)://video/\(UUID().uuidString).mp4")!
    }

    func cancelAll() {
        let running = lock.withLock { () -> [Task<Void, Never>] in
            let all = Array(tasks.values)
            tasks.removeAll()
            return all
        }
        running.forEach { $0.cancel() }
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard loadingRequest.request.url?.scheme == Self.scheme else { return false }
        let id = ObjectIdentifier(loadingRequest)
        let request = UncheckedRequest(loadingRequest)
        lock.withLock {
            tasks[id] = Task { [weak self] in
                await self?.serve(request)
                self?.lock.withLock { _ = self?.tasks.removeValue(forKey: id) }
            }
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let task = lock.withLock { tasks.removeValue(forKey: ObjectIdentifier(loadingRequest)) }
        task?.cancel()
    }

    private func serve(_ wrapped: UncheckedRequest) async {
        let request = wrapped.request
        do {
            let total = try await length()
            if let info = request.contentInformationRequest {
                info.contentType = contentType
                info.contentLength = total
                info.isByteRangeAccessSupported = true
            }
            guard let data = request.dataRequest else {
                queue.async { request.finishLoading() }
                return
            }
            var offset = data.requestedOffset
            let end = data.requestsAllDataToEndOfResource
                ? total
                : min(total, data.requestedOffset + Int64(data.requestedLength))
            while offset < end {
                try Task.checkCancellation()
                let upper = min(end, offset + chunk)
                var bytes = try await fetch(offset..<upper)
                if bytes.isEmpty { break }
                if offset == 0 { YouTubeMP4InitSegment.patchDurations(in: &bytes) }
                let piece = bytes
                queue.async { if !request.isCancelled { data.respond(with: piece) } }
                offset += Int64(piece.count)
            }
            queue.async { if !request.isCancelled { request.finishLoading() } }
        } catch is CancellationError {
            // AVFoundation let go of the request; there is no one left to answer.
        } catch {
            queue.async { if !request.isCancelled { request.finishLoading(with: error) } }
        }
    }

    /// The stream's length: the URL's `clen` usually, else asked for with a one-byte range.
    private func length() async throws -> Int64 {
        if let known = lock.withLock({ knownLength }) { return known }
        var request = URLRequest(url: source)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let (_, response) = try await BitChordHTTP.session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              let range = http.value(forHTTPHeaderField: "Content-Range"),
              let total = range.split(separator: "/").last.flatMap({ Int64($0) }) else {
            throw URLError(.badServerResponse)
        }
        lock.withLock { knownLength = total }
        return total
    }

    private func fetch(_ range: Range<Int64>) async throws -> Data {
        var request = URLRequest(url: source)
        request.timeoutInterval = 20
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        let (data, response) = try await BitChordHTTP.session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        // A server that ignored the range sent the whole file: take the part that was asked for.
        if http.statusCode == 200, range.lowerBound > 0 || data.count > range.count {
            let start = Int(min(range.lowerBound, Int64(data.count)))
            let stop = Int(min(range.upperBound, Int64(data.count)))
            return data.subdata(in: start..<stop)
        }
        return data
    }
}

/// An AVFoundation request carried into a task. It is only ever answered on the loader's queue.
private struct UncheckedRequest: @unchecked Sendable {
    let request: AVAssetResourceLoadingRequest
    init(_ request: AVAssetResourceLoadingRequest) { self.request = request }
}
