import SwiftUI
import XCTest
@testable import SashimiMobile

/// A channel that can't be opened says so on iPhone, iPad and Mac, as it does
/// on the Apple TV: from the guide, Home and a reminder's Watch button.
@MainActor
final class ChannelTuneFailureTests: XCTestCase {
    private var window: UIWindow?
    private var savedServer: String?
    private var said: [String] = []
    private var savedNotifier: StationReminders.Notifier?
    private let message = "Couldn't tune to Sea TV. Try again."
    private let nowPlaying = "GET /VirtualChannels/c1/NowPlaying"

    override func setUp() async throws {
        XCTAssertTrue(ScreenReader.isOn, "no way to read the page")
        savedServer = UserDefaults.standard.string(forKey: "serverURL")
        try await OneChannelServer.start()
        JellyfinRouteStub.reset()
        // "Lighthouse" is on, but its page can't be had.
        JellyfinRouteStub.routes = [
            "GET /VirtualChannels": (200, #"[{"Id":"c1","Name":"Sea TV","TimeZoneId":"UTC","DaypartCount":1}]"#),
            "GET /VirtualChannels/Guide": (200, OneChannelServer.guide()),
            nowPlaying: (200, #"""
            {"ItemId":"i1","StartPositionSeconds":60,"StartUtc":"\#(utc(-1))","EndUtc":"\#(utc(24))"}
            """#)
        ]
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        savedNotifier = StationReminders.shared.notify
        StationReminders.shared.notify = { _, _ in }
        StationReminders.shared.clearAll()
        // Another test's guide may have told it another time.
        StationReminders.shared.follow(ServerClock())
        Announcement.testObserver = { [weak self] in self?.said.append($0) }
    }

    override func tearDown() async throws {
        Announcement.testObserver = nil
        StationReminders.shared.clearAll()
        if let savedNotifier { StationReminders.shared.notify = savedNotifier }
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        await OneChannelServer.stop(savedServer: savedServer)
        JellyfinRouteStub.reset()
    }

    private func utc(_ minutes: Double) -> String { Date().addingTimeInterval(minutes * 60).formatted(.iso8601) }

    private func show(_ page: some View) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        self.window = window
        try await ScreenReader.present(page, in: window)
    }

    private func element(_ name: String) -> NSObject? {
        window.flatMap { ScreenReader.elements(in: $0).first { $0.accessibilityLabel?.hasPrefix(name) == true } }
    }

    private func labels() -> [String] {
        window.map { ScreenReader.elements(in: $0).compactMap(\.accessibilityLabel) } ?? []
    }

    /// The limit only ends a hang.
    private func wait(_ what: String, until isTrue: () -> Bool) async throws {
        for _ in 0..<200 where !isTrue() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(isTrue(), "\(what): \(labels()), said \(said)")
    }

    private func press(_ name: String) async throws {
        try await wait("there is \(name)") { self.element(name) != nil }
        XCTAssertTrue(try XCTUnwrap(element(name)).accessibilityActivate())
    }

    func testTheGuideShowsAndSaysIt() async throws {
        try await show(MobileGuideView())
        try await press("Sea TV, Lighthouse")
        try await wait("the message is on screen") { self.element(self.message) != nil }
        XCTAssertEqual(said, [message])
    }

    /// No answer was taken for a channel that is off air.
    func testAServerThatDoesNotAnswerIsAFailureToo() async throws {
        JellyfinRouteStub.transportFailures = [nowPlaying]
        try await show(MobileGuideView())
        try await press("Sea TV, Lighthouse")
        try await wait("the message is on screen") { self.element(self.message) != nil }
        XCTAssertEqual(said, [message])
    }

    /// Nothing went wrong: the guide loads again and shows what is on.
    func testAChannelThatWentOffAirReloadsTheGuide() async throws {
        JellyfinRouteStub.routes[nowPlaying] = (204, "")
        try await show(MobileGuideView())
        try await press("Sea TV, Lighthouse")
        try await wait("the guide loads again") { JellyfinRouteStub.requests("GET", "/VirtualChannels/Guide").count == 2 }
        XCTAssertEqual(said, [])
    }

    /// The iPhone has no guide: this is how it tunes.
    func testACardOnHomeShowsAndSaysIt() async throws {
        try await show(NavigationStack { PhoneHomeView() })
        try await press("Sea TV")
        try await wait("the message is on screen") { self.element(self.message) != nil }
        XCTAssertEqual(said.filter { $0 == message }, [message])
    }

    /// The banner went away with the first press, whatever came of it.
    func testAReminderSaysItAndCanBeTriedAgain() async throws {
        StationReminders.shared.toggle(.init(
            channelID: "c1", channelName: "Sea TV", title: "Harbour", startsAt: Date().addingTimeInterval(280)))
        try await show(Color.black.mobileStationReminders())
        for times in 1...2 {
            try await press("Watch")
            try await wait("said \(times)×") { self.said.filter { $0 == self.message }.count == times }
            try await wait("the message is on screen") { self.element(self.message) != nil }
            XCTAssertNotNil(element("Harbour"), "the banner is still there: \(labels())")
            try await wait("Watch can be pressed") {
                self.element("Watch")?.accessibilityTraits.contains(.notEnabled) == false
            }
        }
    }
}
