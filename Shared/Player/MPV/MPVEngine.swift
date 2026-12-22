#if os(tvOS) && canImport(Libmpv)
import Combine
import UIKit

/// libmpv behind `PlaybackEngine`. `MPVCore` owns the handle and its event
/// queue; this class reduces the decoded events into one
/// `PlaybackEngineState` and publishes it on the main actor.
@MainActor
final class MPVEngine: PlaybackEngine {
    let kind: PlaybackEngineKind = .mpv

    private let subject = CurrentValueSubject<PlaybackEngineState, Never>(PlaybackEngineState())
    private let host = MPVHostView(frame: .zero)
    private let core: MPVCore
    /// Matches `MPVCore`'s generation: both step once per `load`, in order,
    /// so batches drained before the latest load are dropped here.
    private var loadGeneration = 0
    private var isStopped = false
    private var audioRoute: MPVAudioRouteMonitor?

    var state: PlaybackEngineState { subject.value }
    var statePublisher: AnyPublisher<PlaybackEngineState, Never> { subject.eraseToAnyPublisher() }

    var rate: Float = 1 {
        didSet { core.setProperty("speed", String(rate)) }
    }

    /// Unused on tvOS, kept for iOS.
    var volume: Float = 1 {
        didSet { core.setProperty("volume", String(volume * 100)) }
    }

    init() {
        core = MPVCore(layer: host.metalLayer)
        core.onEvents = { [weak self] generation, events in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.apply(events, generation: generation) }
            }
        }
        core.start()
        audioRoute = MPVAudioRouteMonitor(
            sourceChannels: { [weak self] in self?.state.audioInput?.channels },
            reload: { [weak self] in self?.core.command(["ao-reload"]) }
        )
    }

    deinit {
        core.shutdown()
    }

    func attach(to container: UIView) {
        guard !isStopped else { return }
        host.frame = container.bounds
        host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(host)
    }

    func load(url: URL, startPosition: Double, headers: [String: String], subtitlesOff: Bool) {
        guard !isStopped else { return }
        loadGeneration += 1
        // Nothing (fps, first frame, failure) carries over from the last file.
        var fresh = PlaybackEngineState()
        if !core.isReady { fresh.failure = .loadFailed("mpv failed to initialize") }
        subject.send(fresh)
        let args = MPVLoadCommand.arguments(url: url, startPosition: startPosition, subtitlesOff: subtitlesOff)
        let headerLines = headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        guard url.scheme?.lowercased() == "https" else {
            setTLS(caFile: nil)
            core.load(args, headers: headerLines)
            return
        }
        // The token rides in the headers, so the CA file must be in place
        // before mpv connects. A newer load or a stop meanwhile wins.
        let generation = loadGeneration
        Task { @MainActor [weak self] in
            let caFile = await MPVTLS.caFile(for: url)
            guard let self, !self.isStopped, generation == self.loadGeneration else { return }
            self.setTLS(caFile: caFile)
            self.core.load(args, headers: headerLines)
        }
    }

    private func setTLS(caFile: String?) {
        for (name, value) in MPVTLS.properties(caFile: caFile) {
            core.setProperty(name, value)
        }
    }

    func play() { core.setProperty("pause", "no") }

    func pause() { core.setProperty("pause", "yes") }

    func seek(to seconds: Double) {
        core.command(["seek", String(seconds), "absolute"])
    }

    /// `nil` lets mpv pick (`auto`).
    func select(audioTrackID: Int?) {
        core.setProperty("aid", audioTrackID.map(String.init) ?? "auto")
    }

    func select(subtitleTrackID: Int?) {
        core.setProperty("sid", subtitleTrackID.map(String.init) ?? "no")
    }

    func addExternalSubtitle(file: URL, title: String?, language: String?, select: Bool) {
        core.command(["sub-add", file.path, select ? "select" : "auto", title ?? "", language ?? ""])
    }

    func apply(viewMode: VideoViewMode) {
        for (name, value) in MPVViewModeOptions.properties(for: viewMode) {
            core.setProperty(name, value)
        }
    }

    /// `sub-pos` is the subtitles' bottom as a percentage of the picture's
    /// height (100 = mpv's usual spot); 80 clears the bar and its times.
    func liftSubtitles(_ lifted: Bool) {
        core.setProperty("sub-pos", lifted ? "80" : "100")
        // A paused picture isn't redrawn for the move (seen on the Apple
        // TV): an exact seek to where it is draws the frame again, in place.
        if !state.isPlaying, state.hasRenderedFirstFrame {
            core.command(["seek", "0", "relative+exact"])
        }
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        audioRoute = nil
        host.removeFromSuperview()
        core.shutdown()
    }

    private func apply(_ events: [MPVEvent], generation: Int) {
        guard !isStopped, generation == loadGeneration else { return }
        let next = events.reduce(subject.value) { MPVStateReducer.reduce($0, $1) }
        if next != subject.value { subject.send(next) }
    }
}
#endif
