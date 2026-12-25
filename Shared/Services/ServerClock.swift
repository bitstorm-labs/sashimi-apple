import Foundation

/// The time by the server's clock, which is the one SashimiTV's schedule runs
/// on. A guide lists the programme that is on from the moment it was asked for:
/// by a device clock a few seconds behind, that programme has yet to start.
struct ServerClock: Equatable, Sendable {
    /// How far the server's clock is ahead of the device's; behind, below zero.
    private(set) var isAhead: TimeInterval = 0

    /// A larger difference is no clock error: with nothing on, the first
    /// programme to come can begin halfway through as well.
    private static let largestError: TimeInterval = 600

    init() {}

    /// From the server's time in an answer, and the device's when it asked and
    /// when it was answered. The server read its clock somewhere in between, so
    /// only a time outside of that says the clocks differ.
    init(serverTime: Date, askedAt: Date, answeredAt: Date) {
        if serverTime > answeredAt {
            isAhead = serverTime.timeIntervalSince(answeredAt)
        } else if serverTime < askedAt {
            isAhead = serverTime.timeIntervalSince(askedAt)
        }
        if abs(isAhead) > Self.largestError { isAhead = 0 }
    }

    /// The server's time when the device's clock says `deviceTime`.
    func time(at deviceTime: Date) -> Date { deviceTime.addingTimeInterval(isAhead) }

    /// What the device's clock says when it is `serverTime` on the server.
    func deviceTime(at serverTime: Date) -> Date { serverTime.addingTimeInterval(-isAhead) }
}

extension [ChannelGuide] {
    /// When the server made this guide: programmes under way are listed from
    /// then. Nil when nothing is.
    var serverTime: Date? {
        compactMap { row in
            row.programs.min { $0.startUtc < $1.startUtc }
                .flatMap { $0.startPositionSeconds > 0 ? $0.startUtc : nil }
        }.min()
    }
}

extension ChannelNowPlaying {
    /// When the server gave this answer. Nil in a break, which doesn't say.
    var serverTime: Date? { isBreak ? nil : startUtc.addingTimeInterval(startPositionSeconds) }
}
