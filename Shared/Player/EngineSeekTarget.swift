import Foundation

/// Where an engine was last told to seek, kept until the engine is there. Until
/// then this is the viewer's position: the engine reports none while it seeks,
/// and the one from before the seek is no longer theirs (#1261).
struct EngineSeekTarget: Equatable {
    /// A time this close to the target is the seek's landing. A converted
    /// stream starts at a segment, a few seconds off; two skips are ten apart.
    static let nearby: Double = 5
    /// Once the engine has reported times for this long without seeking, they
    /// are the position, wherever they are: the seek was refused, or landed
    /// far away and was not told apart from an earlier one.
    static let patience: TimeInterval = 2

    let seconds: Double
    /// Something else was still under way when this seek was asked for (an
    /// earlier seek, the load): the next one to finish may not be this one.
    private let isQueued: Bool
    private let restartsBefore: Int
    private var hasStarted = false
    private var reportingSince: Date?

    init(seconds: Double, engine: PlaybackEngineState, replacing previous: EngineSeekTarget?) {
        self.seconds = seconds
        isQueued = previous != nil || engine.isSeeking || !engine.hasRenderedFirstFrame
        restartsBefore = engine.playbackRestarts
    }

    /// Whether the engine's own time is the position again. An engine says that
    /// a seek has started a moment after it is asked: the times before that are
    /// from before the seek.
    mutating func hasLanded(in state: PlaybackEngineState, now: Date) -> Bool {
        // A failed engine is replaced, and the next one starts here.
        guard state.failure == nil else { return false }
        if state.isSeeking {
            hasStarted = true
            reportingSince = nil
            return false
        }
        // A quick seek can be over before its start is seen.
        if state.playbackRestarts != restartsBefore { hasStarted = true }
        guard let time = state.time else { return false }
        if hasStarted, !isQueued || abs(time - seconds) <= Self.nearby { return true }
        let since = reportingSince ?? now
        reportingSince = since
        return now.timeIntervalSince(since) >= Self.patience
    }
}
