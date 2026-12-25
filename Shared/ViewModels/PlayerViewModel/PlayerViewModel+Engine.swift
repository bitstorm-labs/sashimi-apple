import AVFoundation
import Foundation

/// Engine choice and the mpv side of a play: which engine a title is
/// negotiated for, building and wiring the engine once `setupPlayer` has a
/// URL, and turning its state into readiness, resume and end of item.
/// The AVPlayer path never comes through here past `chooseEngine`.
extension PlayerViewModel {
    /// The engine this title plays on, from the Player setting, the
    /// title's video range and the display.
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

    /// The viewer's chosen speed: the engine's rate, else the AVPlayer's
    /// (its `defaultRate`, so a paused player still answers), else 1.
    var playbackSpeed: Float {
        if let engine { return engine.rate }
        return player.map(PlaybackSpeed.current(of:)) ?? 1
    }

    /// Sets the speed on whichever engine plays. AVPlayer goes through
    /// `PlaybackSpeed` so the choice survives a pause.
    func setPlaybackSpeed(_ speed: Float) {
        sessionPlaybackSpeed = speed
        if let engine {
            engine.rate = speed
        } else if let player {
            PlaybackSpeed.apply(speed, to: player)
        }
    }

    /// mpv loads subtitles itself, so a request that may direct play puts
    /// none in the stream: a subtitle must not force a transcode. A forced
    /// transcode (`mayDirectPlay` false) keeps it, as AVPlayer's does: the
    /// stream is re-encoded anyway, and an image track can only be burned in.
    func engineTrackRequest(
        _ request: StreamTrackRequest, engine kind: PlaybackEngineKind, mayDirectPlay: Bool
    ) -> StreamTrackRequest {
        guard kind.demuxesEverything, mayDirectPlay else { return request }
        var request = request
        request.subtitleStreamIndex = StreamTrackRequest.noSubtitle
        return request
    }

    /// The request to send again when an mpv request that may direct play
    /// (so it asked for no subtitle) came back a transcode while the viewer's
    /// subtitle can only travel in the stream (a burn-in; Plex embedded
    /// text). Nil when nothing needs asking.
    func engineSubtitleRetry(
        engine kind: PlaybackEngineKind, mayDirectPlay: Bool, sent: StreamTrackRequest, source: MediaSourceInfo?
    ) -> StreamTrackRequest? {
        guard kind.demuxesEverything, mayDirectPlay, let source, source.transcodingUrl?.isEmpty == false else { return nil }
        var withSubtitle = sent
        withSubtitle.subtitleStreamIndex = trackRequest(
            mediaSourceId: source.id, streams: source.mediaStreams ?? [], source: source
        ).subtitleStreamIndex
        return withSubtitle.carriesSubtitleInStream ? withSubtitle : nil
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
        engineMediaLogged = false
        engineTrackPicksApplied = false
        engineAddedSubtitleStreams = []
        engineAddedSubtitleURLs = [:]
        engineLastTrackSelection = nil
        engineInStreamSubtitle = nil
        engineAttemptClock = EngineAttemptClock()
        self.engine = engine
        engine.rate = sessionPlaybackSpeed
        #if os(tvOS)
        setupRemoteCommands()
        engineRemoteCommandsInstalled = true
        #endif
        pendingEngineURL = (url, headers)
        engineStateCancellable = engine.statePublisher
            .sink { [weak self] state in self?.engineStateChanged(state, generation: generation) }
    }

    /// This play's subtitle choice is off: no pick this session and
    /// subtitles off in Settings (where "Off" in the menu also lands). Only
    /// the load uses it; once the engine lists its tracks the session's picks
    /// take over (`engineTracksListed`).
    var engineSubtitlesOff: Bool {
        sessionSubtitlePreference == nil && !playbackSettings.subtitlesEnabled
    }

    /// Hands the engine its stream at the pending resume point. Returns
    /// false on the AVPlayer path.
    func loadEngineIfActive(startsPaused: Bool = false) -> Bool {
        guard let engine, let pending = pendingEngineURL else { return false }
        // The TV's mode first: mpv doesn't ask for one itself.
        applyDisplayCriteria()
        engine.load(
            url: pending.url,
            startPosition: Double(pendingResumeTicks) / 10_000_000,
            headers: pending.headers,
            subtitlesOff: engineSubtitlesOff
        )
        if startsPaused { engine.pause() } else { engine.play() }
        // The menus from the source right away (a transcode's never change);
        // a direct play's ticks follow once the engine lists its tracks
        // (`engineTracksListed`).
        loadAllTracks()
        return true
    }

    func engineStateChanged(_ state: PlaybackEngineState, generation: PlaybackGeneration) {
        guard isCurrentPlaybackGeneration(generation) else { return }
        noteEngineProgress(state)
        logEngineMedia(state)
        if let failure = state.failure {
            engineIsPlaying = false
            handleEngineTrigger(EngineFallbackPolicy.Trigger(failure), generation: generation)
            return
        }
        engineIsPlaying = state.isPlaying && !state.didEnd
        followEngineTrackSelection(state)
        applyEngineInStreamSubtitle(state)
        engineTracksListed(state)
        // Ready as AVPlayer's item is ready: the file is open (mpv knows its
        // duration), not when a frame is drawn. The player screen gives its
        // loading cover up a moment after this, and an audio-only item or a
        // video track that fails to decode never draws a frame: keyed on the
        // first frame, the spinner sat over a playing (or silent) item for good.
        if state.hasRenderedFirstFrame || state.duration != nil, !isPlayerReady {
            isPlayerReady = true
        }
        clearPendingResumeOnFirstFrame(state)
        if state.isPlaying, state.hasRenderedFirstFrame { noteStreamPlays() }
        // `keep-open=yes` holds the last frame, and a seek back clears
        // `eof-reached`: only a rising edge ends the item.
        let endedNow = state.didEnd && !engineDidEnd
        engineDidEnd = state.didEnd
        if endedNow {
            Task { await handlePlaybackEnded(itemID: generation.itemID, attempt: generation.attempt) }
        }
    }

    /// One line per load of what mpv parsed from the file, written the first
    /// time the state has both video info and tracks. Counts and ids only:
    /// no titles, file names or URLs.
    func logEngineMedia(_ state: PlaybackEngineState) {
        guard !engineMediaLogged, let video = state.videoInfo,
              !(state.audioTracks.isEmpty && state.subtitleTracks.isEmpty) else { return }
        engineMediaLogged = true
        diag(.tracks, [
            PlayerDiagnostics.field("phase", "engine-media"),
            "video=\(video.width)x\(video.height)",
            PlayerDiagnostics.field("fps", video.fps ?? state.reportedFPS),
            PlayerDiagnostics.field("transfer", video.transfer),
            PlayerDiagnostics.field("primaries", video.primaries),
            PlayerDiagnostics.field("hwdec", state.decodePath),
            PlayerDiagnostics.field("audioTracks", state.audioTracks.count),
            PlayerDiagnostics.field("subtitleTracks", state.subtitleTracks.count),
            PlayerDiagnostics.field("audioID", state.selectedAudioTrackID),
            PlayerDiagnostics.field("subtitleID", state.selectedSubtitleTrackID),
            PlayerDiagnostics.field("chapters", state.chapters.count)
        ])
    }

    /// The resume point is the viewer's position until the engine shows its
    /// first frame after the load, wherever that lands: from then on the
    /// engine's clock is the position, as AVPlayer's is once its resume seek
    /// completes (`applyPendingResumeSeekIfNeeded`). A landing far from the
    /// target (a transcode's keyframe grid, a server that ignored `start=`)
    /// is logged, not waited for, or every report would resend the old point.
    func clearPendingResumeOnFirstFrame(_ state: PlaybackEngineState) {
        guard pendingResumeTicks > 0, state.hasRenderedFirstFrame, !state.isSeeking,
              let time = state.time else { return }
        let target = Double(pendingResumeTicks) / 10_000_000
        let drift = abs(time - target)
        if drift > 3 {
            diag(.seek, [
                PlayerDiagnostics.field("phase", "engine-resume-landed"),
                PlayerDiagnostics.field("targetSeconds", target),
                PlayerDiagnostics.field("landedSeconds", time),
                PlayerDiagnostics.field("driftSeconds", drift)
            ])
        }
        pendingResumeTicks = 0
    }
}

extension PlayerViewModel {
    /// The track request to send again when the response's source resolves
    /// the viewer's choice differently from what was sent; nil otherwise.
    func resolvedTrackRetry(
        sent: StreamTrackRequest, source: MediaSourceInfo?, engine: PlaybackEngineKind, mayDirectPlay: Bool
    ) -> StreamTrackRequest? {
        guard let source else { return nil }
        let resolved = engineTrackRequest(
            trackRequest(mediaSourceId: source.id, streams: source.mediaStreams ?? [], source: source),
            engine: engine, mayDirectPlay: mayDirectPlay
        )
        let needsRetry = PlaybackSelection.needsTrackRetry(
            sent: sent,
            resolved: resolved,
            serverAudioStreamIndex: source.defaultAudioStreamIndex,
            sourceIdentifiesStreams: client.kind != .plex
        )
        return needsRetry ? resolved : nil
    }

    /// Original quality needs mpv; any other engine goes back to Auto.
    func leaveOriginalQuality(unlessOn engine: PlaybackEngineKind) {
        guard engine != .mpv else { return }
        leaveOriginalQuality(reason: "engine-\(engine.rawValue)")
    }
}
