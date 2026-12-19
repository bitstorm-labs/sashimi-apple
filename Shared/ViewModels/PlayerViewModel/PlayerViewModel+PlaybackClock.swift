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
    /// seeks, its last reported position: a failure or a stop mid-seek
    /// after the resume landed must not read as 0.
    func currentPlaybackSeconds() -> Double? {
        if let engine { return engine.state.time ?? engineLastKnownTime }
        return player?.currentItem?.currentTime().seconds
    }

    func playbackDurationSeconds() -> Double? {
        if let engine { return engine.state.duration }
        return player?.currentItem?.duration.seconds
    }

    // swiftlint:disable discouraged_optional_boolean
    /// Nil when nothing is loaded, so a report is skipped rather than sent
    /// as playing or paused.
    func playbackIsPaused() -> Bool? {
        if let engine { return engine.state.isPaused }
        return player.map { $0.timeControlStatus == .paused }
    }
    // swiftlint:enable discouraged_optional_boolean

    func pausePlayback() {
        if let engine {
            engine.pause()
        } else {
            player?.pause()
        }
    }

    func resumePlayback() {
        if let engine {
            engine.play()
        } else {
            player?.play()
        }
    }

    /// Remote play/pause toggle on an engine.
    func toggleEnginePlayback(_ engine: any PlaybackEngine) -> MPRemoteCommandHandlerStatus {
        if engine.state.isPaused {
            engine.play()
        } else {
            engine.pause()
        }
        return .success
    }

    /// Remote skip on an engine, from its clock. Fails while it has none
    /// (before the first frame, mid-seek).
    func skipEngine(_ engine: any PlaybackEngine, by delta: Double) -> MPRemoteCommandHandlerStatus {
        guard let time = engine.state.time else { return .commandFailed }
        engine.seek(to: max(0, time + delta))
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
