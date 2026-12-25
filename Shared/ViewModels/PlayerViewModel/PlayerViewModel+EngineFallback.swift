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

    /// One failure of the current engine attempt. The engine's later
    /// reports are dropped here, so one failure is decided once; the
    /// decision and the rebuild follow on the next turn
    /// (`fallBack(from:trigger:generation:)`).
    func handleEngineTrigger(_ trigger: EngineFallbackPolicy.Trigger, generation: PlaybackGeneration) {
        guard isCurrentPlaybackGeneration(generation), let failed = engine else { return }
        engineStateCancellable = nil
        cancelEngineStartDeadline()
        // The engine that was told to skip is going: its guard must not
        // suppress the skip button or auto-skip on what comes next.
        engineSkippedSegmentID = nil
        Task { [weak self] in
            await self?.fallBack(from: failed, trigger: trigger, generation: generation)
        }
    }

    /// Lets a transition already in flight (another stream change, an
    /// episode change) finish, then acts only if the failed engine is still
    /// the one playing this title: a title the viewer has left, or an engine
    /// that transition already replaced, is not rebuilt and the policy is
    /// left untouched. Otherwise decide and rebuild, with nothing awaited in
    /// between, so the rebuild cannot be refused for a transition.
    ///
    /// The wait is re-checked right before deciding (a transition can start
    /// again between the wake-up and the guard) and bounded by
    /// `engineFallbackTransitionTimeout`. A transition still running then is
    /// stuck, and a rebuild would be refused anyway, so the play gives up:
    /// the dead engine is stopped and the error screen offers a retry rather
    /// than a frozen picture.
    private func fallBack(from failed: any PlaybackEngine, trigger: EngineFallbackPolicy.Trigger, generation: PlaybackGeneration) async {
        if transitionState.isTransitioning {
            diag(.loadBegin, fallbackFields(trigger, generation) + [PlayerDiagnostics.field("outcome", "waiting-for-transition")])
        }
        let deadline = ContinuousClock.now + engineFallbackTransitionTimeout
        while transitionState.isTransitioning, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard isCurrentPlaybackGeneration(generation), engine === failed else {
            diag(.loadBegin, fallbackFields(trigger, generation) + [PlayerDiagnostics.field("outcome", "superseded")])
            return
        }
        guard !transitionState.isTransitioning else {
            diagFailure(.loadBegin, fallbackFields(trigger, generation) + [PlayerDiagnostics.field("outcome", "transition-timeout")])
            retireEngine()
            let failure = PlayerError.sourceNotPlayable
            error = failure
            errorMessage = failure.localizedDescription
            return
        }

        // Not mpv's fault, or not worth finding out: the stream that played
        // a moment ago comes back, on mpv.
        if await returnToEarlierStream(generation: generation) { return }

        let playedSeconds = engineFallback.playedSeconds
        let decision = engineFallback.decide(trigger)
        diag(.loadBegin, fallbackFields(trigger, generation) + [
            PlayerDiagnostics.field("playedSeconds", playedSeconds),
            PlayerDiagnostics.field("decision", decision == .retryMPV ? "retry-mpv" : "avplayer")
        ])
        switch decision {
        case .retryMPV:
            engineFallback.noteRetryStarted()
        case .fallBackToAVPlayer:
            lastEngineFallbackReason = trigger.reason
        }
        if await !rebuildStream(for: .engineFallback(reason: trigger.reason)) {
            diagFailure(.loadBegin, fallbackFields(trigger, generation) + [PlayerDiagnostics.field("outcome", "rebuild-refused")])
        }
    }

    private func fallbackFields(_ trigger: EngineFallbackPolicy.Trigger, _ generation: PlaybackGeneration) -> [String] {
        [
            PlayerDiagnostics.field("phase", "engine-fallback"),
            PlayerDiagnostics.field("item", generation.itemID),
            PlayerDiagnostics.field("reason", trigger.reason)
        ]
    }
}
