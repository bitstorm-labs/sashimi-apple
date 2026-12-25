import AVFoundation
import Foundation

/// How the player follows the AirPlay route. All of it injectable: tests have
/// no receiver.
struct AirPlayWatch {
    var pollInterval: Duration = .seconds(1)
    /// The player's video is on the receiver.
    var isShowing: @MainActor (AVPlayer?) -> Bool = { $0?.isExternalPlaybackActive == true }
    var routeIsAirPlay: () -> Bool = AirPlayReceiver.routeIsAirPlay
    var takesFullStream: () async -> Bool = AirPlayReceiver.takesFullStream
    var task: Task<Void, Never>?
    var observer: NSKeyValueObservation?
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
        #endif
    }

    /// `isExternalPlaybackActive` of the current player, once when it is made
    /// and on every change.
    func videoRouteChanged(isOnReceiver: Bool, generation: PlaybackGeneration) {
        guard isCurrentPlaybackGeneration(generation), !isOfflinePlayback else { return }
        airPlay.task?.cancel()
        receiver.note(isPlaying: false)
        if isOnReceiver {
            guard !receiver.isRefused else { return }
            noteReceiverPlayback(isPlaying: player?.timeControlStatus == .playing)
            guard !receiver.isChosen else { return }
            // The usual one, until it is known what the receiver is.
            receiver = ReceiverPlayback(stream: .full, playingSince: receiver.playingSince)
            airPlay.task = Task { [weak self] in await self?.chooseReceiverStream(generation: generation) }
        } else if receiver.stream != nil || receiver.isRefused {
            airPlay.task = Task { [weak self] in await self?.waitForReceiverToGo(generation: generation) }
        }
    }

    func noteReceiverPlayback(isPlaying: Bool) {
        receiver.note(isPlaying: isPlaying && airPlay.isShowing(player))
    }

    private func chooseReceiverStream(generation: PlaybackGeneration) async {
        let stream: ReceiverStream = await airPlay.takesFullStream() ? .full : .safe
        while isCurrentPlaybackGeneration(generation), !Task.isCancelled, receiver.stream == .full {
            if canReplaceStreamForReceiver {
                // With no subtitle to burn in, the full stream is already
                // playing. One picked later asks for its own stream.
                if stream == .safe || lacksSubtitleInPicture {
                    prepare(for: .send(stream))
                    Task { await rebuildStream(for: .airPlay(stream, afterFailure: false)) }
                }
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
            guard receiver.isRefused || !airPlay.isShowing(player) else { return }
            withoutRoute = airPlay.routeIsAirPlay() ? 0 : withoutRoute + 1
            soundOnly = !receiver.isRefused && player?.timeControlStatus == .playing ? soundOnly + 1 : 0
            guard withoutRoute >= 2 || soundOnly >= 10 else { continue }
            if receiver.isRefused {
                receiver = ReceiverPlayback()
                player?.allowsExternalPlayback = true
                return
            }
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

    // MARK: - Failures

    /// What a failure needs instead of the usual ladder, which works through
    /// kinds of stream the receiver can't play either.
    func receiverStep(isStall: Bool) -> ReceiverPlayback.Step? {
        guard !isOfflinePlayback else { return nil }
        var receiver = receiver
        receiver.note(isPlaying: receiver.playingSince != nil)
        return receiver.step(ladderIsUsedUp: recoveryDecision(isStall: isStall) == .giveUp)
    }

    func take(_ step: ReceiverPlayback.Step) async {
        guard !transitionState.isTransitioning else { return }
        prepare(for: step)
        error = nil
        errorMessage = nil
        await rebuildStream(for: Self.change(for: step))
    }

    /// The stream was set up and then failed: an earlier one or another one
    /// for the receiver takes its place. False when there is neither, and
    /// the usual recovery is next.
    func replaceFailedPlayer(generation: PlaybackGeneration) async -> Bool {
        if await returnToEarlierStream(generation: generation) { return true }
        guard isCurrentPlaybackGeneration(generation), receiverStep(isStall: false) != nil else { return false }
        await waitForTransition(generation: generation)
        // Something newer has replaced it, or the viewer has left.
        guard isCurrentPlaybackGeneration(generation), let step = receiverStep(isStall: false) else { return true }
        await take(step)
        return true
    }

    /// A stream can fail while the change that made it is still fetching
    /// segments.
    func waitForTransition(generation: PlaybackGeneration) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while transitionState.isTransitioning, isCurrentPlaybackGeneration(generation), ContinuousClock.now < deadline {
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
        switch step {
        case .send(let stream): receiver = ReceiverPlayback(stream: stream, isChosen: true)
        case .playHere: receiver = ReceiverPlayback(isRefused: true)
        }
        resetRecoveryState()
    }

    private static func change(for step: ReceiverPlayback.Step) -> StreamChange {
        switch step {
        case .send(let stream): return .airPlay(stream, afterFailure: true)
        case .playHere: return .airPlayRefused
        }
    }
}
