import AVFoundation
import Foundation
#if os(iOS)
import UIKit
#endif

/// Keeps the app running in the background while nothing plays, from one
/// stream to the next. iOS only lets it run on by itself while something does.
@MainActor
final class PlaybackGap {
    #if os(iOS)
    private var task = UIBackgroundTaskIdentifier.invalid
    var isHeld: Bool { task != .invalid }
    /// iOS ended it. Asking again in the same gap would get no time.
    private var hasRunOut = false

    nonisolated init() {}

    func begin() {
        guard !isHeld, !hasRunOut else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: "next-stream") { [weak self] in
            MainActor.assumeIsolated { self?.runOut() }
        }
    }

    func runOut() {
        end()
        hasRunOut = true
    }

    func end() {
        hasRunOut = false
        guard isHeld else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
    #else
    nonisolated init() {}
    func begin() {}
    func end() {}
    #endif
}

/// How the player follows the AirPlay route. All of it injectable: tests have
/// no receiver.
struct AirPlayWatch {
    var pollInterval: Duration = .seconds(1)
    /// The player's video is on the receiver.
    var isShowing: @MainActor (AVPlayer?) -> Bool = { $0?.isExternalPlaybackActive == true }
    var route: () -> AirPlayRoute? = AirPlayReceiver.route
    var takesFullStream: () async -> Bool = AirPlayReceiver.takesFullStream
    var task: Task<Void, Never>?
    /// The app was left while the video is on the receiver. Playback goes on,
    /// and this ends it once the receiver is gone (#1204).
    var stopsWithoutReceiver: Task<Void, Never>?
    var playsWithoutTheApp: Bool { stopsWithoutReceiver != nil }
    let gap = PlaybackGap()
    var observer: NSKeyValueObservation?
    var routeObserver: NSObjectProtocol?

    mutating func stopObserving() {
        observer?.invalidate()
        observer = nil
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeObserver = nil
    }
}

/// AirPlay video (#1199). The receiver fetches the stream from the server
/// itself, and a TV with built-in AirPlay is far pickier than this device.
///
/// An Apple TV or a Mac keeps the stream it gets today. Any other receiver,
/// or one that can't be recognised, is sent the safe stream at once rather
/// than after a first failure: the failure is what the viewer sees, it can
/// take many seconds to show, and the TV has to be started again after it.
extension PlayerViewModel {
    /// Watches the player that was just made.
    func followAirPlay(generation: PlaybackGeneration?) {
        #if os(iOS)
        player?.allowsExternalPlayback = !receiver.isRefused
        airPlay.observer = player?.observe(\.isExternalPlaybackActive, options: [.initial]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self, let generation, self.player === observed else { return }
                self.videoRouteChanged(isOnReceiver: self.airPlay.isShowing(observed), generation: generation)
            }
        }
        // From one receiver straight to another the video never leaves
        // AirPlay, and only the sound's route tells.
        airPlay.routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, let generation else { return }
                self.airPlayRouteChanged(generation: generation)
            }
        }
        #endif
    }

    /// `isExternalPlaybackActive` of the current player, once when it is made
    /// and on every change.
    func videoRouteChanged(isOnReceiver: Bool, generation: PlaybackGeneration) {
        guard isCurrentPlaybackGeneration(generation), !isOfflinePlayback else { return }
        airPlay.task?.cancel()
        receiver.note(isPlaying: false)
        if isOnReceiver {
            if isAnotherReceiver { receiver = ReceiverPlayback() }
            guard !receiver.isRefused else { return }
            noteReceiverPlayback(isPlaying: player?.timeControlStatus == .playing)
            guard !receiver.isChosen else { return }
            // The usual one, until it is known what the receiver is.
            let playingSince = receiver.playingSince
            receiver = ReceiverPlayback(stream: .full, route: airPlay.route(), placeTicks: livePositionTicks() ?? 0)
            receiver.playingSince = playingSince
            airPlay.task = Task { [weak self] in await self?.chooseReceiverStream(generation: generation) }
        } else if receiver.stream != nil || receiver.isRefused {
            airPlay.task = Task { [weak self] in await self?.waitForReceiverToGo(generation: generation) }
        }
    }

    /// The sound's route changed, perhaps to another receiver: what was found
    /// out about the last one doesn't hold for it.
    func airPlayRouteChanged(generation: PlaybackGeneration) {
        guard isCurrentPlaybackGeneration(generation), !isOfflinePlayback, isAnotherReceiver else { return }
        if receiver.isRefused {
            allowReceiverAgain()
        } else if airPlay.isShowing(player) {
            videoRouteChanged(isOnReceiver: true, generation: generation)
        }
        // Else the video isn't there yet, and asks when it is.
    }

    /// Notes the receiver too, if its route wasn't known yet.
    private var isAnotherReceiver: Bool {
        guard receiver.stream != nil || receiver.isRefused, let route = airPlay.route() else { return false }
        guard let known = receiver.route else {
            receiver.route = route
            return false
        }
        return !route.isSameDevice(as: known)
    }

    private func allowReceiverAgain() {
        receiver = ReceiverPlayback()
        player?.allowsExternalPlayback = true
    }

    func noteReceiverPlayback(isPlaying: Bool) {
        let isPlaying = isPlaying && airPlay.isShowing(player)
        receiver.note(isPlaying: isPlaying)
        if isPlaying, let ticks = livePositionTicks() { receiver.placeTicks = ticks }
    }

    private func chooseReceiverStream(generation: PlaybackGeneration) async {
        let stream: ReceiverStream = await airPlay.takesFullStream() ? .full : .safe
        while isCurrentPlaybackGeneration(generation), !Task.isCancelled, receiver.stream == .full {
            if canReplaceStreamForReceiver {
                // Often it is playing already: the full one with no subtitle
                // to burn in (one picked later asks for its own stream), or
                // the safe one the receiver before this got.
                let playing: ReceiverStream = activeTrackRequest?.receiver == .safe ? .safe : .full
                if stream != playing || (stream == .full && lacksSubtitleInPicture) {
                    prepare(for: .send(stream))
                    Task { await rebuildStream(for: .airPlay(stream, afterFailure: false)) }
                }
                receiver.stream = stream
                receiver.isChosen = true
                return
            }
            try? await Task.sleep(for: airPlay.pollInterval / 5)
        }
    }

    /// AirPlay has ended once the video is back on this device and so is the
    /// sound. The video alone is away from the receiver for a moment on every
    /// stream change; for longer, the receiver only takes sound.
    private func waitForReceiverToGo(generation: PlaybackGeneration) async {
        var (withoutRoute, soundOnly) = (0, 0)
        while (try? await Task.sleep(for: airPlay.pollInterval)) != nil, isCurrentPlaybackGeneration(generation) {
            // With the app left, the end of AirPlay is the end of playback.
            // `appIsBack` starts this again.
            guard !airPlay.playsWithoutTheApp else { return }
            guard receiver.isRefused || !airPlay.isShowing(player) else { return }
            withoutRoute = airPlay.route() != nil ? 0 : withoutRoute + 1
            soundOnly = !receiver.isRefused && player?.timeControlStatus == .playing ? soundOnly + 1 : 0
            if receiver.isRefused, withoutRoute >= 2 || isAnotherReceiver {
                allowReceiverAgain()
                return
            }
            guard withoutRoute >= 2 || soundOnly >= 10 else { continue }
            if canReplaceStreamForReceiver || playbackEnded {
                leaveReceiver()
                return
            }
        }
    }

    /// Back to the stream this device plays, unless it is playing already.
    private func leaveReceiver() {
        let built = activeTrackRequest
        receiver = ReceiverPlayback()
        // It was lowered for the receiver.
        if autoSteppedDown {
            selectedQuality = .auto
            autoSteppedDown = false
        }
        guard !playbackEnded, episodeUpNext == nil,
              built?.receiver == .safe || (built?.receiver == .full && built?.carriesSubtitleInStream == true) else { return }
        resetRecoveryState()
        // Unstructured, as every rebuild is: its teardown cancels the caller.
        Task { await rebuildStream(for: .airPlayEnded) }
    }

    /// The first moment the stream can be replaced: it has been started from
    /// the right position, and nothing else is replacing it.
    private var canReplaceStreamForReceiver: Bool {
        !transitionState.isTransitioning && !isLoading && !isHandlingEnd && !playbackEnded && episodeUpNext == nil
            && startedAttempt == playbackAttempt
    }

    /// The viewer's pick or preference is a subtitle the stream was not asked
    /// for. Not what the menu says: with a receiver on, it can't tick one
    /// that isn't in the picture.
    private var lacksSubtitleInPicture: Bool {
        guard let source = currentMediaSource else { return false }
        let wanted = trackRequest(mediaSourceId: source.id, streams: source.mediaStreams ?? [], source: source)
        return wanted.carriesSubtitleInStream && wanted.subtitleStreamIndex != activeTrackRequest?.subtitleStreamIndex
    }

    // MARK: - Leaving the app

    /// Also true while a stream change takes the video off the receiver, and
    /// for a download, which has no stream to choose.
    var videoIsOnReceiver: Bool { receiver.stream != nil || airPlay.isShowing(player) }

    /// The app was left with the video on the receiver. `stop` is called when
    /// the receiver is gone, or didn't play the video after all.
    func playOnWithoutTheApp(stop: @escaping @MainActor () -> Void) {
        // An Up Next card that was up already goes on to the next episode.
        resumeUpNextCountdown()
        airPlay.stopsWithoutReceiver?.cancel()
        airPlay.stopsWithoutReceiver = Task { [weak self, gap = airPlay.gap] in
            defer { gap.end() }
            var (withoutRoute, soundOnly) = (0, 0)
            while let self {
                try? await Task.sleep(for: self.airPlay.pollInterval)
                // Cancelled as the sleep ended: the app is in front again.
                guard !Task.isCancelled else { return }
                if self.isBetweenStreams { gap.begin() } else { gap.end() }
                if self.airPlay.isShowing(self.player) || self.isBetweenStreams {
                    (withoutRoute, soundOnly) = (0, 0)
                } else {
                    withoutRoute = self.airPlay.route() != nil ? 0 : withoutRoute + 1
                    // Paused, it isn't playing where nobody sees it. A stream
                    // that failed can read as paused too.
                    let isPaused = self.playbackIsPaused() == true && self.errorMessage == nil
                    soundOnly += isPaused ? 0 : 1
                }
                guard self.receiver.isRefused || withoutRoute >= 2 || soundOnly >= 10 else { continue }
                self.airPlay.stopsWithoutReceiver = nil
                return stop()
            }
        }
    }

    /// Nothing plays for now, but something is about to.
    private var isBetweenStreams: Bool {
        transitionState.isTransitioning || isLoading || (isHandlingEnd && !playbackEnded) || episodeUpNext?.isCountingDown == true
    }

    /// The app is back: the end of AirPlay is again a change of stream.
    func appIsBack() {
        guard airPlay.playsWithoutTheApp else { return }
        airPlay.stopsWithoutReceiver?.cancel()
        airPlay.stopsWithoutReceiver = nil
        guard let item = currentItem else { return }
        videoRouteChanged(
            isOnReceiver: airPlay.isShowing(player),
            generation: PlaybackGeneration(itemID: item.id, attempt: playbackAttempt)
        )
    }

    // MARK: - Failures

    /// What a failure needs instead of the usual ladder, which works through
    /// kinds of stream the receiver can't play either.
    func receiverStep(isStall: Bool) -> ReceiverPlayback.Step? {
        guard !isOfflinePlayback else { return nil }
        var receiver = receiver
        receiver.note(isPlaying: receiver.playingSince != nil)
        return receiver.step(ladderIsUsedUp: recoveryDecision(isStall: isStall) == .giveUp, isStall: isStall)
    }

    /// False when another change holds the stream and nothing was done.
    @discardableResult
    func take(_ step: ReceiverPlayback.Step) async -> Bool {
        guard !transitionState.isTransitioning, currentItem != nil else { return false }
        prepare(for: step)
        error = nil
        errorMessage = nil
        return await rebuildStream(for: Self.change(for: step))
    }

    /// The stream was set up and then failed: an earlier one or another one
    /// for the receiver takes its place. False when there is neither, and
    /// the usual recovery is next.
    func replaceFailedPlayer(generation: PlaybackGeneration) async -> Bool {
        if await returnToEarlierStream(generation: generation) { return true }
        guard isCurrentPlaybackGeneration(generation), receiverStep(isStall: false) != nil else { return false }
        // However long it takes: the item fails only once, so nothing would
        // ask again.
        await waitForTransition(generation: generation, limit: nil)
        // Something newer has replaced it, or the viewer has left.
        guard isCurrentPlaybackGeneration(generation) else { return true }
        guard let step = receiverStep(isStall: false) else { return false }
        return await take(step)
    }

    /// A stream can fail while the change that made it is still fetching
    /// segments.
    func waitForTransition(generation: PlaybackGeneration, limit: Duration? = .seconds(10)) async {
        let deadline = limit.map { ContinuousClock.now + $0 }
        while transitionState.isTransitioning, isCurrentPlaybackGeneration(generation), !Task.isCancelled {
            if let deadline, ContinuousClock.now >= deadline { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// A stream change could not be set up, and the caller holds the
    /// transition: the stream before a lowering comes back, or this device
    /// goes on in place of the receiver. False when it was neither.
    func replaceFailedStream(of item: BaseItemDto, after change: StreamChange, error: Error) async -> Bool {
        if await replaceFailedLowering(of: item, error: error) { return true }
        guard case .airPlay = change else { return false }
        prepare(for: .playHere)
        playSessionId = nil
        await replaceStream(for: .airPlayRefused, item: item)
        return true
    }

    private func prepare(for step: ReceiverPlayback.Step) {
        // Near zero, the clock of a player that failed isn't the viewer's.
        let live = livePositionTicks() ?? 0
        var next = ReceiverPlayback(
            route: receiver.route ?? airPlay.route(), placeTicks: live > 100_000_000 ? live : max(live, receiver.placeTicks)
        )
        switch step {
        case .send(let stream):
            next.stream = stream
            next.isChosen = true
            next.hasRetriedSlowStart = stream == .safe && receiver.stream == .safe
        case .playHere:
            next.isRefused = true
        }
        receiver = next
        resetRecoveryState()
    }

    private static func change(for step: ReceiverPlayback.Step) -> StreamChange {
        switch step {
        case .send(let stream): return .airPlay(stream, afterFailure: true)
        case .playHere: return .airPlayRefused
        }
    }
}
