import XCTest
@testable import Sashimi

final class StationRemindersTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func reminder(_ title: String, at date: Date) -> StationReminders.Reminder {
        .init(channelID: "c", channelName: "Unscripted", title: title, startsAt: date)
    }

    func testNothingIsAnnouncedBeforeTheFiveMinuteLead() {
        let r = reminder("Survivor", at: start)
        XCTAssertNil(StationReminders.announcement(in: [r], at: start.addingTimeInterval(-6 * 60), excluding: []))
        XCTAssertEqual(StationReminders.announcement(in: [r], at: start.addingTimeInterval(-5 * 60), excluding: [])?.title, "Survivor")
    }

    func testAnAnnouncementStaysRelevantBrieflyAfterTheStartThenLapses() {
        let r = reminder("Survivor", at: start)
        XCTAssertNotNil(StationReminders.announcement(in: [r], at: start.addingTimeInterval(4 * 60), excluding: []))
        XCTAssertNil(StationReminders.announcement(in: [r], at: start.addingTimeInterval(6 * 60), excluding: []))
    }

    func testEachReminderIsAnnouncedOnceAndTheSoonestComesFirst() {
        let early = reminder("Early", at: start)
        let late = reminder("Late", at: start.addingTimeInterval(120))
        let now = start.addingTimeInterval(-60)
        XCTAssertEqual(StationReminders.announcement(in: [late, early], at: now, excluding: [])?.title, "Early")
        XCTAssertEqual(StationReminders.announcement(in: [late, early], at: now, excluding: [early.id])?.title, "Late")
    }

    @MainActor
    func testTogglingPersistsAndPastRemindersAreDropped() {
        let defaults = UserDefaults(suiteName: "StationRemindersTests.\(UUID().uuidString)")!
        let store = StationReminders(defaults: defaults)
        let r = reminder("Survivor", at: start)
        store.toggle(r)
        XCTAssertTrue(StationReminders(defaults: defaults).isSet(channelID: "c", startsAt: start))

        store.tick(deviceNow: start.addingTimeInterval(10 * 60))
        XCTAssertFalse(store.reminders.isEmpty, "the device's clock may be wrong, and the server hasn't told the time yet")

        store.follow(ServerClock())
        store.tick(deviceNow: start.addingTimeInterval(10 * 60))
        XCTAssertTrue(store.reminders.isEmpty)
        XCTAssertFalse(StationReminders(defaults: defaults).isSet(channelID: "c", startsAt: start))
    }

    // MARK: The server's clock (#1201)

    /// The guide offers a reminder half a minute before the start. The device's
    /// clock says that was five and a half minutes ago.
    @MainActor
    func testAClockThatIsAheadDoesNotDropAReminder() throws {
        let store = try makeStore(serverIsAhead: -360)

        store.tick(deviceNow: start.addingTimeInterval(330))

        XCTAssertEqual(store.reminders.count, 1)
        XCTAssertEqual(store.due?.title, "Survivor")
    }

    @MainActor
    func testAClockThatIsBehindDoesNotDelayAReminder() throws {
        let store = try makeStore(serverIsAhead: 180)

        store.tick(deviceNow: start.addingTimeInterval(-7 * 60))

        XCTAssertEqual(store.due?.title, "Survivor", "four minutes to go")
        XCTAssertEqual(store.notificationTime(for: reminder("Survivor", at: start)), start.addingTimeInterval(-8 * 60))
    }

    /// The notification of an earlier launch may have been set by a clock that
    /// was put right since.
    @MainActor
    func testNotificationsAreSetAgainOnceTheServerTellsTheTime() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "StationRemindersTests.\(UUID().uuidString)"))
        StationReminders(defaults: defaults, notify: { _, _ in }).toggle(reminder("Survivor", at: start))
        var set: [Date?] = []
        let store = StationReminders(defaults: defaults) { set.append($1) }
        func follow(_ serverIsAhead: TimeInterval) {
            store.follow(ServerClock(serverTime: start.addingTimeInterval(serverIsAhead), askedAt: start, answeredAt: start))
        }

        follow(0)
        XCTAssertEqual(set, [start.addingTimeInterval(-5 * 60)], "the first answer of a launch")
        follow(3)
        XCTAssertEqual(set.count, 1, "seconds don't matter")
        follow(6)
        XCTAssertEqual(set.last, start.addingTimeInterval(-5 * 60 - 6), "small steps add up")
        follow(180)
        XCTAssertEqual(set.last, start.addingTimeInterval(-8 * 60))

        store.clearAll()
        XCTAssertEqual(set.last, .some(nil))
    }

    /// One reminder, on a device the server's clock is `serverIsAhead` of.
    @MainActor
    private func makeStore(serverIsAhead: TimeInterval) throws -> StationReminders {
        let store = StationReminders(defaults: try XCTUnwrap(UserDefaults(suiteName: "StationRemindersTests.\(UUID().uuidString)")))
        store.toggle(reminder("Survivor", at: start))
        store.follow(ServerClock(serverTime: start.addingTimeInterval(serverIsAhead), askedAt: start, answeredAt: start))
        return store
    }
}
