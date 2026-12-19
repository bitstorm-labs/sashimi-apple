import Foundation

/// When Home next reloads the SashimiTV row: just after the soonest programme
/// on it ends, so a finished programme is not left on screen.
enum ChannelRefreshSchedule {
    /// Only a ceiling, for when nothing ends soon and because the schedule can
    /// be rebuilt underneath us when the library changes.
    static let ceiling: TimeInterval = 300

    /// The shortest wait. An end time already past (a card the server has
    /// not moved on yet) used to mean a reload every second for as long as
    /// Home stayed open.
    static let minimumWait: TimeInterval = 15

    static func wait(untilSoonestOf endTimes: [Date], now: Date = Date()) -> TimeInterval {
        // +1s so we wake just after the boundary, not exactly on it, and
        // the server has already rolled over when we ask. A past end time is
        // a server that has not rolled over yet: ask again after the floor.
        let wait = endTimes.min().map { $0.timeIntervalSince(now) + 1 } ?? ceiling
        return min(max(wait, minimumWait), ceiling)
    }
}
