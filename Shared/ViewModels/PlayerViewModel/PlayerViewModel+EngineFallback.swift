import Foundation

/// mpv failing during a play: a load failure, no first frame within the
/// start deadline, or an error goes to `EngineFallbackPolicy`, which either
/// retries mpv once or falls back to AVPlayer (today's screen). Both rebuild
/// the item through `rebuildStream(for: .engineFallback)`, so the position,
/// the outgoing session and the tracks carry over as for any stream change.
extension PlayerViewModel {
    /// Arms the start deadline for the engine attempt `logAndPlay` just
    /// loaded. Met by a first frame or the clock moving (see
    /// `noteEngineProgress`).
    func armEngineStartDeadline(generation: PlaybackGeneration) {
        cancelEngineStartDeadline()
        let deadline = engineStartDeadline
        engineStartDeadlineTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(deadline))
            guard !Task.isCancelled, let self, self.isCurrentPlaybackGeneration(generation) else { return }
            self.engineStartDeadlineTask = nil
            self.handleEngineTrigger(.noAudioOrVideo, generation: generation)
        }
    }

    func cancelEngineStartDeadline() {
        engineStartDeadlineTask?.cancel()
        engineStartDeadlineTask = nil
    }

    /// Counts wall-clock playing time for the policy and disarms the start
    /// deadline once the engine has shown a frame or its clock has moved.
    func noteEngineProgress(_ state: PlaybackEngineState) {
        let now = engineNow()
        if let since = engineAttemptClock.playingSince {
            engineFallback.recordPlaying(now.timeIntervalSince(since))
        }
        let playing = state.isPlaying && !state.isBuffering && state.time != nil && state.failure == nil
        engineAttemptClock.playingSince = playing ? now : nil

        guard engineStartDeadlineTask != nil else { return }
        if engineAttemptClock.firstTime == nil {
            engineAttemptClock.firstTime = state.time
        }
        var clockMoved = false
        if let time = state.time, let first = engineAttemptClock.firstTime {
            clockMoved = time - first >= 0.5
        }
        if state.hasRenderedFirstFrame || clockMoved {
            cancelEngineStartDeadline()
        }
    }

    /// One failure of the current engine attempt: decide, then rebuild on
    /// the next turn. The engine's later reports are dropped here, so one
    /// failure is decided once; the rebuild re-checks the generation, so a
    /// title the viewer has already left is not rebuilt.
    func handleEngineTrigger(_ trigger: EngineFallbackPolicy.Trigger, generation: PlaybackGeneration) {
        guard isCurrentPlaybackGeneration(generation), engine != nil else { return }
        engineStateCancellable = nil
        cancelEngineStartDeadline()
        // The engine that was told to skip is going: its guard must not
        // suppress the skip button or auto-skip on what comes next.
        engineSkippedSegmentID = nil

        let playedSeconds = engineFallback.playedSeconds
        let decision = engineFallback.decide(trigger)
        diag(.loadBegin, [
            PlayerDiagnostics.field("phase", "engine-fallback"),
            PlayerDiagnostics.field("item", generation.itemID),
            PlayerDiagnostics.field("reason", trigger.reason),
            PlayerDiagnostics.field("playedSeconds", playedSeconds),
            PlayerDiagnostics.field("decision", decision == .retryMPV ? "retry-mpv" : "avplayer")
        ])
        switch decision {
        case .retryMPV:
            engineFallback.noteRetryStarted()
        case .fallBackToAVPlayer:
            lastEngineFallbackReason = trigger.reason
        }

        let change = StreamChange.engineFallback(reason: trigger.reason)
        Task { [weak self] in
            guard let self, self.isCurrentPlaybackGeneration(generation) else { return }
            let rebuilt = await self.rebuildStream(for: change)
            if !rebuilt {
                self.diagFailure(.loadBegin, [
                    PlayerDiagnostics.field("phase", "engine-fallback"),
                    PlayerDiagnostics.field("item", generation.itemID),
                    PlayerDiagnostics.field("outcome", "transition-in-flight")
                ])
            }
        }
    }
}
