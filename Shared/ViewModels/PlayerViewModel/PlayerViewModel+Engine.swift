import Foundation

/// Engine choice and the mpv side of a play: which engine a title is
/// negotiated for, building and wiring the engine once `setupPlayer` has a
/// URL, and turning its state into readiness, resume and end of item.
/// The AVPlayer path never comes through here past `chooseEngine`.
extension PlayerViewModel {
    /// The engine this title plays on, from the Player setting, the title's
    /// video range and the display.
    func chooseEngine(for item: BaseItemDto, videoRangeType: String?) -> PlaybackEngineKind {
        PlaybackEngineSelection.engine(
            setting: playbackSettings.playerEngine,
            videoRangeType: videoRangeType,
            displaySupportsDolbyVision: displaySupportsDolbyVision(),
            mpvAvailable: mpvAvailable,
            // After a fallback, mpv is refused for the rest of this play.
            mpvRefusedThisPlay: engineFallback.fellBack,
            isOffline: isOfflinePlayback
        )
    }

    /// An item handed over without streams (Continue Watching, Top Shelf,
    /// Plex) chose mpv under Automatic on no range at all. The response
    /// knows the source: re-decide from it. Non-nil only when the answer
    /// changes, so the caller asks again with that engine's profile.
    func redecidedEngine(for item: BaseItemDto, chosen: PlaybackEngineKind, response: PlaybackInfoResponse) -> PlaybackEngineKind? {
        guard chosen == .mpv, playbackSettings.playerEngine == .automatic,
              !PlaybackEngineSelection.hasVideoStream(in: item.mediaStreams),
              let streams = response.mediaSources?.first?.mediaStreams,
              PlaybackEngineSelection.hasVideoStream(in: streams) else { return nil }
        let decided = chooseEngine(for: item, videoRangeType: PlaybackEngineSelection.videoRangeType(in: streams))
        return decided == chosen ? nil : decided
    }

    /// mpv loads subtitles itself, so its requests never put one in the
    /// stream: a subtitle must not force a transcode.
    func engineTrackRequest(_ request: StreamTrackRequest, engine kind: PlaybackEngineKind) -> StreamTrackRequest {
        guard kind.demuxesEverything else { return request }
        var request = request
        request.subtitleStreamIndex = StreamTrackRequest.noSubtitle
        return request
    }

    /// Builds the engine `setupPlayer` chose and parks the URL for
    /// `logAndPlay`. Nothing AVPlayer-specific is built.
    func prepareEngine(_ kind: PlaybackEngineKind, url: URL, generation: PlaybackGeneration) throws {
        guard let made = makePlaybackEngine(kind) else {
            diagFailure(.streamSelected, [
                PlayerDiagnostics.field("engine", kind.rawValue),
                PlayerDiagnostics.field("outcome", "engine-unavailable")
            ])
            throw PlayerError.sourceNotPlayable
        }
        hlsPlaylistLoader = nil
        // Headers stay empty: the stream URL carries its own token, as it
        // does for AVPlayer.
        startEngine(made, url: url, headers: [:], generation: generation)
    }

    /// Attaches `engine` as the item's player and subscribes to its state.
    /// The load itself waits for `logAndPlay`, which knows the start point.
    func startEngine(_ engine: any PlaybackEngine, url: URL, headers: [String: String], generation: PlaybackGeneration) {
        engineDidEnd = false
        engineAttemptClock = EngineAttemptClock()
        self.engine = engine
        pendingEngineURL = (url, headers)
        engineStateCancellable = engine.statePublisher
            .sink { [weak self] state in self?.engineStateChanged(state, generation: generation) }
    }

    /// Hands the engine its stream at the pending resume point. Returns
    /// false on the AVPlayer path.
    func loadEngineIfActive() -> Bool {
        guard let engine, let pending = pendingEngineURL else { return false }
        engine.load(url: pending.url, startPosition: Double(pendingResumeTicks) / 10_000_000, headers: pending.headers)
        engine.play()
        return true
    }

    func engineStateChanged(_ state: PlaybackEngineState, generation: PlaybackGeneration) {
        guard isCurrentPlaybackGeneration(generation) else { return }
        noteEngineProgress(state)
        if let failure = state.failure {
            handleEngineTrigger(EngineFallbackPolicy.Trigger(failure), generation: generation)
            return
        }
        if state.hasRenderedFirstFrame, !isPlayerReady {
            isPlayerReady = true
        }
        // The resume point is the viewer's position until the engine's own
        // clock reaches it (mirrors `applyPendingResumeSeekIfNeeded`).
        if pendingResumeTicks > 0, !state.isSeeking, let time = state.time,
           abs(time - Double(pendingResumeTicks) / 10_000_000) <= 3 {
            pendingResumeTicks = 0
        }
        // `keep-open=yes` holds the last frame, and a seek back clears
        // `eof-reached`: only a rising edge ends the item.
        let endedNow = state.didEnd && !engineDidEnd
        engineDidEnd = state.didEnd
        if endedNow {
            Task { await handlePlaybackEnded(itemID: generation.itemID, attempt: generation.attempt) }
        }
    }
}
