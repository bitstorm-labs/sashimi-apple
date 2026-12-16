import Foundation

/// What a play does when mpv fails: a load failure, no picture or sound
/// within `startDeadline`, or an error before `establishedPlaybackSeconds`
/// of playing falls back to AVPlayer; an error later than that retries mpv
/// once at the same position, then falls back. One value per play of a
/// title (`loadMedia` starts a fresh one), so a fallback never outlives it.
struct EngineFallbackPolicy: Equatable {
    static let startDeadline: TimeInterval = 15
    static let establishedPlaybackSeconds: TimeInterval = 30

    enum Trigger: Equatable {
        case loadFailed(String)
        case noAudioOrVideo
        case error(String)

        var reason: String {
            switch self {
            case .loadFailed(let message), .error(let message): return message
            case .noAudioOrVideo: return "no audio or video within \(Int(EngineFallbackPolicy.startDeadline)) s"
            }
        }
    }

    enum Decision: Equatable {
        case retryMPV
        case fallBackToAVPlayer
    }

    /// Wall-clock seconds spent playing on mpv in this attempt, not the file
    /// position: a resume at 40:00 that errors 5 s in has played 5 s.
    private(set) var playedSeconds: TimeInterval = 0
    private(set) var mpvRetried = false
    /// mpv is refused for the rest of this play of this title.
    private(set) var fellBack = false

    mutating func recordPlaying(_ seconds: TimeInterval) {
        guard seconds.isFinite, seconds > 0 else { return }
        playedSeconds += seconds
    }

    /// Anything after a retry, or before 30 s played, falls back; an error
    /// on established playback retries mpv once.
    mutating func decide(_ trigger: Trigger) -> Decision {
        if case .error = trigger, !mpvRetried, playedSeconds >= Self.establishedPlaybackSeconds {
            mpvRetried = true
            return .retryMPV
        }
        fellBack = true
        return .fallBackToAVPlayer
    }

    /// The retried engine starts its own 30 s count.
    mutating func noteRetryStarted() {
        playedSeconds = 0
    }
}

extension EngineFallbackPolicy.Trigger {
    init(_ failure: PlaybackEngineFailure) {
        switch failure {
        case .loadFailed(let message): self = .loadFailed(message)
        case .playbackError(let message): self = .error(message)
        }
    }
}

/// One engine attempt's start, for the view model: the first time the
/// engine reported (the start deadline is met once it moves 0.5 s past it)
/// and since when it has been playing (feeds `recordPlaying`).
struct EngineAttemptClock: Equatable {
    var firstTime: Double?
    var playingSince: Date?
}
