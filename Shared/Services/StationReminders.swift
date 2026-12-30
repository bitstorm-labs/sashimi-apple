import Foundation
#if os(iOS)
import UserNotifications
#endif

/// "Remind me" for programmes in the SashimiTV guide.
///
/// Kept on the device: a reminder is about this screen in this room, not the
/// account. Five minutes before the programme the app shows a banner; on iOS
/// a local notification is scheduled too, because the app may not be open.
@MainActor
final class StationReminders: ObservableObject {
    static let shared = StationReminders()

    struct Reminder: Codable, Hashable, Identifiable {
        let channelID: String
        let channelName: String
        let title: String
        let startsAt: Date

        var id: String { "\(channelID)-\(Int(startsAt.timeIntervalSince1970))" }
    }

    /// How far ahead of the start the banner appears, and how long after the
    /// start it stays relevant ("is on now").
    static let lead: TimeInterval = 5 * 60
    static let grace: TimeInterval = 5 * 60

    @Published private(set) var reminders: [Reminder]
    /// The reminder being announced, if any.
    @Published private(set) var due: Reminder?

    /// The clock the programmes start by. Nil until this launch's first
    /// answer about what is on.
    private var clock: ServerClock?
    /// The clock this launch set the notifications by. An earlier launch may
    /// have gone by another one, so until then they are not to be trusted.
    private var notificationsClock: ServerClock?

    /// Sets a reminder's notification for a time by the device's clock, or
    /// takes it away.
    typealias Notifier = @MainActor (Reminder, Date?) -> Void
    /// Tests put their own here, or the system would ask them for permission.
    var notify: Notifier

    private let defaults: UserDefaults
    private let key = "stationReminders.v1"
    private var announced: Set<String> = []

    init(defaults: UserDefaults = .standard, notify: Notifier? = nil) {
        self.defaults = defaults
        self.notify = notify ?? Self.setNotification
        if let data = defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode([Reminder].self, from: data) {
            reminders = saved
        } else {
            reminders = []
        }
    }

    func isSet(channelID: String, startsAt: Date) -> Bool {
        reminders.contains { $0.channelID == channelID && Int($0.startsAt.timeIntervalSince1970) == Int(startsAt.timeIntervalSince1970) }
    }

    func toggle(_ reminder: Reminder) {
        if let index = reminders.firstIndex(where: { $0.id == reminder.id }) {
            reminders.remove(at: index)
            notify(reminder, nil)
        } else {
            reminders.append(reminder)
            notify(reminder, notificationTime(for: reminder))
        }
        save()
    }

    /// The server has told the time. Notifications set by another one are set
    /// again.
    func follow(_ clock: ServerClock) {
        self.clock = clock
        if let set = notificationsClock, abs(clock.isAhead - set.isAhead) < 5 { return }
        notificationsClock = clock
        for reminder in reminders { notify(reminder, notificationTime(for: reminder)) }
    }

    /// The time in the guide when the device's clock says `deviceTime`.
    func time(at deviceTime: Date) -> Date { (clock ?? ServerClock()).time(at: deviceTime) }

    /// When the notification comes, by the device's clock.
    func notificationTime(for reminder: Reminder) -> Date {
        (clock ?? ServerClock()).deviceTime(at: reminder.startsAt.addingTimeInterval(-Self.lead))
    }

    /// Advance the clock: drop reminders long past and pick one to announce.
    /// None is dropped by a clock that may be wrong.
    func tick(deviceNow: Date = Date()) {
        let now = time(at: deviceNow)
        let before = reminders.count
        if clock != nil { reminders.removeAll { $0.startsAt.addingTimeInterval(Self.grace) < now } }
        if reminders.count != before { save() }

        if let current = due, current.startsAt.addingTimeInterval(Self.grace) < now {
            due = nil
        }
        if due == nil, let next = Self.announcement(in: reminders, at: now, excluding: announced) {
            announced.insert(next.id)
            due = next
        }
    }

    func dismiss() { due = nil }

    func remove(_ reminder: Reminder) {
        guard reminders.contains(reminder) else { return }
        toggle(reminder)
        if due == reminder { due = nil }
    }

    func clearAll() {
        for reminder in reminders { notify(reminder, nil) }
        reminders = []
        due = nil
        save()
    }

    /// The reminder to announce now: the soonest one inside its window that has
    /// not been announced yet. Pure, so the timing rules are testable.
    nonisolated static func announcement(in reminders: [Reminder], at now: Date, excluding: Set<String>) -> Reminder? {
        reminders
            .filter { !excluding.contains($0.id) }
            .filter { now >= $0.startsAt.addingTimeInterval(-lead) && now < $0.startsAt.addingTimeInterval(grace) }
            .min { $0.startsAt < $1.startsAt }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(reminders) { defaults.set(data, forKey: key) }
    }

    private static func setNotification(_ reminder: Reminder, at fireAt: Date?) {
        #if os(iOS)
        let center = UNUserNotificationCenter.current()
        guard let fireAt, fireAt > Date() else {
            center.removePendingNotificationRequests(withIdentifiers: [reminder.id])
            return
        }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = String(localized: "Starts at \(ClockTime.time(reminder.startsAt)) on \(reminder.channelName).")
            content.sound = .default
            content.userInfo = ["stationID": reminder.channelID]
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fireAt)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            // Replaces the one already waiting for this reminder.
            center.add(UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger))
        }
        #endif
    }
}
