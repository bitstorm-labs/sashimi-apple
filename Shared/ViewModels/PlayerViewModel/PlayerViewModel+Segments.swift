import Foundation
import AVFoundation
import Combine

extension PlayerViewModel {
    // MARK: - Skip Intro/Credits

    func fetchSegments(itemId: String, expectedGeneration: PlaybackGeneration? = nil) async {
        do {
            let fetchedSegments = try await client.getMediaSegments(itemId: itemId)
            guard expectedGeneration.map(isCurrentPlaybackGeneration) ?? true else { return }
            segments = fetchedSegments
        } catch {
            guard expectedGeneration.map(isCurrentPlaybackGeneration) ?? true else { return }
            // Segments not available - silently ignore (server may not have intro-skipper plugin)
            segments = []
        }
    }

    func setupSegmentTracking() {
        if let engine {
            var lastTime: Double?
            var wasSeeking = false
            engineTickCancellable = engine.statePublisher
                .sink { [weak self] state in
                    guard let self else { return }
                    // A seek that has run its course, or an engine error,
                    // ends the skip guard: a tick still inside the segment
                    // then means the skip did not land, so offer it again.
                    if (wasSeeking && !state.isSeeking) || state.failure != nil {
                        self.engineSkippedSegmentID = nil
                    }
                    wasSeeking = state.isSeeking
                    guard let seconds = state.time, seconds != lastTime else { return }
                    lastTime = seconds
                    self.checkCurrentSegment(at: seconds)
                }
            return
        }
        guard let player else { return }

        // Check position every 0.5 seconds for segment detection
        let interval = CMTime(seconds: 0.5, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        let token = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                self?.checkCurrentSegment(at: time.seconds)
            }
        }
        segmentObserver = (token, player)
    }

    private func checkCurrentSegment(at currentSeconds: Double) {
        // A channel runs on the clock: skipping an intro, by hand or
        // automatically, would put the viewer ahead of the schedule and the
        // next programme would start late. Live TV has no skip button.
        guard !isWatchingStation else { return }
        // Find if we're currently in any skippable segment
        let skippableTypes: [MediaSegmentType] = [.intro, .outro, .recap, .preview]
        let activeSegment = segments.first { segment in
            skippableTypes.contains(segment.type) &&
            currentSeconds >= segment.startSeconds &&
            currentSeconds < segment.endSeconds
        }
        // An engine's ticks can still land inside a segment it was just told
        // to skip (mpv applies the seek a moment later): neither skip it
        // again nor offer the button. The first tick outside ends that.
        if let skipped = engineSkippedSegmentID {
            guard activeSegment?.id != skipped else { return }
            engineSkippedSegmentID = nil
        }

        if let segment = activeSegment {
            if currentSegment?.id != segment.id {
                currentSegment = segment

                // Check if we should auto-skip this segment type
                let shouldAutoSkip: Bool
                switch segment.type {
                case .intro, .recap:
                    shouldAutoSkip = playbackSettings.autoSkipIntro
                case .outro, .preview:
                    shouldAutoSkip = playbackSettings.autoSkipCredits
                default:
                    shouldAutoSkip = false
                }

                if shouldAutoSkip {
                    skipCurrentSegment()
                } else {
                    showingSkipButton = true
                }
            }
        } else {
            if currentSegment != nil {
                currentSegment = nil
                showingSkipButton = false
            }
        }
    }

    /// Returns where the engine was sent (nil: nothing to skip, the
    /// end-of-playback flow ran, or AVPlayer seeks), so the mpv bar can move
    /// there at once rather than wait for the seek to land.
    @discardableResult
    func skipCurrentSegment() -> Double? {
        guard let segment = currentSegment, hasActivePlayback else { return nil }
        showingSkipButton = false
        currentSegment = nil

        // If this skip lands at (or within ~2s of) the end — typical for a
        // credits/outro segment — run the end-of-playback flow directly.
        // Seeking to the exact end does NOT post AVPlayerItemDidPlayToEndTime,
        // so auto-play-next would otherwise never fire (issue #241).
        let duration = playbackDurationSeconds() ?? 0
        if duration.isFinite, duration > 0, segment.endSeconds >= duration - 2.0 {
            guard let itemID = currentItem?.id else { return nil }
            let attempt = playbackAttempt
            Task { await handlePlaybackEnded(itemID: itemID, attempt: attempt) }
            return nil
        }

        let targetTime = CMTime(seconds: segment.endSeconds, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        diag(.seek, [
            PlayerDiagnostics.field("phase", "skip-segment"),
            PlayerDiagnostics.field("segmentType", segment.type.rawValue),
            PlayerDiagnostics.field("targetSeconds", segment.endSeconds)
        ])
        if engine != nil {
            engineSkippedSegmentID = segment.id
            return seekEngine(to: segment.endSeconds)
        }
        // Exact: AVPlayer's default tolerance may stop at a keyframe seconds
        // short of the end, and the pill would come straight back.
        player?.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
        return nil
    }

    func cleanupSegmentTracking() {
        if let segmentObserver {
            segmentObserver.player.removeTimeObserver(segmentObserver.token)
        }
        segmentObserver = nil
        engineTickCancellable = nil
        engineSkippedSegmentID = nil
        segments = []
        currentSegment = nil
        showingSkipButton = false
    }
}
