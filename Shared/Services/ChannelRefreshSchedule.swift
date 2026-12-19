import Foundation

/// When Home next reloads the SashimiTV row: just after the soonest programme
/// on it ends, so a finished programme is not left on screen.
enum ChannelRefreshSchedule {
    /// Only a ceiling, for when nothing ends soon and because the schedule can
    /// be rebuilt underneath us when the library changes.
    static let ceiling: TimeInterval = 300

    static func wait(untilSoonestOf endTimes: [Date], now: Date = Date()) -> TimeInterval {
        // +1s so we wake just after the boundary, not exactly on it, and
        // the server has already rolled over when we ask.
        let wait = endTimes.min().map { max(1, $0.timeIntervalSince(now) + 1) } ?? ceiling
        return min(wait, ceiling)
    }
}
