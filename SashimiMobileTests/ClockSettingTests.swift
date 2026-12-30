import XCTest
@testable import SashimiMobile

/// 24-Hour Time on iPhone, iPad and Mac (#1008): the device's own format until
/// it is set, then the setting, under the key every Sashimi app syncs.
@MainActor
final class ClockSettingTests: XCTestCase {
    private let key = ClockTime.settingKey
    private let path = "/DisplayPreferences/sashimi-settings"
    private var suiteName = ""
    private var defaults = UserDefaults.standard
    private var host = ""

    override func setUp() async throws {
        try await super.setUp()
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        suiteName = "ClockSettingTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        host = "stub-\(UUID().uuidString.lowercased()).local"
    }

    override func tearDown() async throws {
        JellyfinClient.testURLProtocolClasses = []
        defaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    func testUnsetShowsTheDevicesFormatAndThenTheSetting() {
        XCTAssertEqual(ClockTime.preference(defaults), .system)
        XCTAssertTrue(ClockTime.shows24Hour(defaults, locale: Locale(identifier: "de_DE")))
        XCTAssertFalse(ClockTime.shows24Hour(defaults, locale: Locale(identifier: "en_US")))

        defaults.set(false, forKey: key)
        XCTAssertFalse(ClockTime.shows24Hour(defaults, locale: Locale(identifier: "de_DE")))
        defaults.set(true, forKey: key)
        XCTAssertTrue(ClockTime.shows24Hour(defaults, locale: Locale(identifier: "en_US")))
    }

    /// The region's clock, and the device's own 24-Hour Time switch over it:
    /// the untouched toggle says what the times look like.
    func testUntouchedItShowsTheDevicesOwnFormat() throws {
        let afternoon = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 26, hour: 15, minute: 51)))
        let devices: [(region: String, clock: Locale.HourCycle?, is24Hour: Bool)] = [
            ("en_US", nil, false), ("en_US", .zeroToTwentyThree, true), ("de_DE", nil, true), ("de_DE", .oneToTwelve, false)
        ]
        for device in devices {
            var components = Locale.Components(identifier: device.region)
            components.hourCycle = device.clock
            let locale = Locale(components: components)
            XCTAssertEqual(ClockTime.shows24Hour(defaults, locale: locale), device.is24Hour, locale.identifier)
            var style = Date.FormatStyle(date: .omitted, time: .shortened)
            style.locale = locale
            XCTAssertEqual(afternoon.formatted(style).contains("15:51"), device.is24Hour, "as drawn: \(locale.identifier)")
        }
        XCTAssertNil(defaults.object(forKey: key), "looking at it chooses nothing")
    }

    /// The toggle writes the key the times are drawn from.
    func testTheToggleDrivesTheTimes() throws {
        let standard = UserDefaults.standard
        let before = standard.object(forKey: key)
        defer { standard.set(before, forKey: key) }
        let afternoon = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 26, hour: 15, minute: 51)))

        PlaybackSettings.shared.shows24HourTime = true
        XCTAssertTrue(PlaybackSettings.shared.shows24HourTime)
        XCTAssertEqual(ClockTime.time(afternoon), "15:51")
        PlaybackSettings.shared.shows24HourTime = false
        XCTAssertFalse(PlaybackSettings.shared.shows24HourTime)
        XCTAssertTrue(ClockTime.time(afternoon).hasPrefix("3:51"))
    }

    /// Turned off on a 24-hour iPhone: "off" is also what an unset value
    /// reads as, and it still has to reach the other devices.
    func testTheFirstChoiceIsSentEvenWhenItIsOff() async throws {
        let sync = try service(stored: [:])
        sync.start()
        await sync.reconcile()
        XCTAssertTrue(JellyfinRouteStub.requests("POST", path, host: host).isEmpty, "unset: nothing to send")

        defaults.set(false, forKey: key)
        sync.noteLocalChanges()
        await sync.reconcile()

        let body = try XCTUnwrap(JellyfinRouteStub.requests("POST", path, host: host).last?.body)
        XCTAssertEqual(SettingsSync.customPrefs(in: body)[key], #"{"t":5000,"v":false}"#)
    }

    func testAnAppleTVsChoiceArrives() async throws {
        let sync = try service(stored: [key: #"{"v":true,"t":200}"#])
        sync.start()
        await sync.reconcile()
        sync.noteLocalChanges()

        XCTAssertEqual(ClockTime.preference(defaults), .twentyFourHour)
        XCTAssertEqual(sync.stamps[key], 200, "applied, not a change made here")
    }

    private func service(stored prefs: [String: String]) throws -> SettingsSyncService {
        let entry: [String: Any] = ["Id": "sashimi-settings", "Client": "sashimi", "CustomPrefs": prefs]
        let body = try XCTUnwrap(String(bytes: try JSONSerialization.data(withJSONObject: entry), encoding: .utf8))
        JellyfinRouteStub.routes["GET \(path)"] = (200, body)
        JellyfinRouteStub.routes["POST \(path)"] = (204, "")
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://\(host)")), accessToken: "token", userId: "me")
        return SettingsSyncService(defaults: defaults, client: { client }, now: { 5_000 }, pushDelay: .zero, capabilities: { .jellyfin },
                                   account: { SettingsSyncAccount(serverID: "s1", userID: "me") }, savedAccounts: { [] })
    }
}
