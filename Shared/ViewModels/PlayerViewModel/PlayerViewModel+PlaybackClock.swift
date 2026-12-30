import AVFoundation
import Combine
import Foundation
import MediaPlayer

/// The one place position, duration and pause state are read, and pause and
/// resume are sent. With a `PlaybackEngine` attached (mpv) they go to the
/// engine; with none, each runs the AVPlayer expression the call sites used
/// before the seam, unchanged.
extension PlayerViewModel {
    /// Something is loaded to play: an engine or an AVPlayer.
    var hasActivePlayback: Bool { engine != nil || player != nil }

    /// Seconds into the item. Nil before the engine's first frame (the
    /// pending resume point covers that window, #593). While the engine
    /// seeks, where it is going: what the bar shows is also what is saved,
    /// reported and gone on from (#1261). With no target, its last reported
    /// position, never 0.
    func currentPlaybackSeconds() -> Double? {
        if let engine { return engineSeekTarget?.seconds ?? engine.state.time ?? engineLastKnownTime }
        return player?.currentItem?.currentTime().seconds
    }

    /// Every seek on an engine goes through here. Clamped to the title; with no
    /// known length only to 0. Returns where it went, nil with no engine.
    @discardableResult
    func seekEngine(to seconds: Double) -> Double? {
        guard let engine, seconds.isFinite else { return nil }
        var target = max(seconds, 0)
        if let duration = playbackDurationSeconds(), duration.isFinite, duration > 0 { target = min(target, duration) }
        // Before the seek, so that no answer to it is missed.
        engineSeekTarget = EngineSeekTarget(seconds: target, engine: engine.state, replacing: engineSeekTarget)
        engine.seek(to: target)
        return target
    }

    /// Follows the engine's reports: its position, and the end of a seek.
    func followEngineClock(_ state: PlaybackEngineState) {
        if let time = state.time { engineLastKnownTime = time }
        if engineSeekTarget?.hasLanded(in: state, now: engineNow()) == true { engineSeekTarget = nil }
    }

    func playbackDurationSeconds() -> Double? {
        if let engine { return engine.state.duration }
        return player?.currentItem?.duration.seconds
    }

    // swiftlint:disable discouraged_optional_boolean
    /// Nil when nothing is loaded, so a report is skipped rather than sent
    /// as playing or paused. During a change the viewer didn't ask for, what
    /// they want the new stream to do.
    func playbackIsPaused() -> Bool? {
        if automaticSwitch.isRunning { return automaticSwitch.isPaused }
        if let engine { return engine.state.isPaused }
        return player.map { $0.timeControlStatus == .paused }
    }
    // swiftlint:enable discouraged_optional_boolean

    func pausePlayback() {
        notePause(true)
        silencePlayer()
    }

    /// Pauses what is about to be replaced: not a pause by the viewer.
    func silencePlayer() {
        if let engine {
            engine.pause()
        } else {
            player?.pause()
        }
    }

    func resumePlayback() {
        notePause(false)
        // The change starts the new stream itself, once its tracks are set.
        guard !automaticSwitch.isRunning else { return }
        if let engine {
            engine.play()
        } else {
            player?.play()
        }
    }

    /// Play/pause toggle on an engine, or while a change the viewer didn't
    /// ask for is running.
    func togglePlayback() {
        if playbackIsPaused() == true { resumePlayback() } else { pausePlayback() }
    }

    /// Skip on an engine from where the viewer is, so quick presses add up.
    /// Fails before the first frame, when that isn't known.
    func skipEngine(by delta: Double) -> MPRemoteCommandHandlerStatus {
        guard let position = currentPlaybackSeconds(), seekEngine(to: position + delta) != nil else { return .commandFailed }
        return .success
    }

    /// Stops and drops the engine, and lets the TV go back to its default
    /// mode (every exit and the fallback to AVPlayer come through here).
    /// `forReload`: a rebuild follows, which replaces or settles the mode
    /// (`releaseDisplayCriteria`). A no-op on the AVPlayer path.
    func retireEngine(forReload: Bool = false) {
        releaseDisplayCriteria(forReload: forReload)
        engineTickCancellable = nil
        engineStateCancellable = nil
        engineDidEnd = false
        cancelEngineStartDeadline()
        engineAttemptClock = EngineAttemptClock()
        guard let outgoing = engine else { return }
        engine = nil
        outgoing.stop()
        // mpv has read its sideloaded subtitles; their copies can go.
        EngineSubtitleFiles.removeAll()
        #if os(tvOS)
        // A fallback hands playback to AVPlayerViewController, which puts
        // its own handlers on the command center; ours would run as well.
        // A reload starts the next engine, which installs them again.
        if engineRemoteCommandsInstalled, !forReload {
            removeRemoteCommandTargets()
            engineRemoteCommandsInstalled = false
        }
        #endif
    }
}
