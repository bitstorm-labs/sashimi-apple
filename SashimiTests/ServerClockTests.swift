import SwiftUI
import XCTest
@testable import Sashimi

/// The schedule runs on the server's clock. A device whose own is off sees the
/// same things on as everybody else (#1198).
@MainActor
final class ServerClockTests: XCTestCase {
    /// The device's clock in these tests; the server's differs by the test.
    private static let device = Date(timeIntervalSince1970: 1_800_000_000)

    private let reminders = StationReminders(defaults: UserDefaults(suiteName: "ServerClockTests") ?? .standard)

    // MARK: The guide

    private struct GuideStub: GuideClient {
        let guide: [ChannelGuide]
        func getChannelGuide(hours: Double) async throws -> [ChannelGuide] { guide }
        func getChannelNowPlaying(channelId: String) async throws -> ChannelNowPlaying? { nil }
        func getItem(itemId: String) async throws -> BaseItemDto { throw URLError(.fileDoesNotExist) }
    }

    /// What the plugin answers at `server`: the programme on since ten minutes,
    /// listed from now on, and the one after it.
    private func guide(at server: Date, isOn: Bool = true, endsIn: TimeInterval = 1200) throws -> [ChannelGuide] {
        try JSONDecoder().decode([ChannelGuide].self, from: Data(Self.guideJSON(at: server, isOn: isOn, endsIn: endsIn).utf8))
    }

    nonisolated static func guideJSON(at server: Date, isOn: Bool = true, endsIn: TimeInterval = 1200) -> String {
        func utc(_ date: Date) -> String { date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
        let end = server.addingTimeInterval(endsIn)
        let first = #"{"ItemId":"i1","Name":"Lighthouse","Type":"Movie","StartUtc":"\#(utc(server))","EndUtc":"\#(utc(end))","StartPositionSeconds":\#(isOn ? 600 : 0)}"#
        let second = #"{"ItemId":"i2","Name":"Harbour","Type":"Movie","StartUtc":"\#(utc(end))","EndUtc":"\#(utc(end.addingTimeInterval(3600)))","StartPositionSeconds":0}"#
        return #"[{"Id":"c1","Name":"Movies","Programs":[\#(first),\#(second)]}]"#
    }

    private func loadedGuide(_ guide: [ChannelGuide]) async throws -> GuideViewModel {
        let device = Self.device
        let model = GuideViewModel(client: GuideStub(guide: guide), reminders: reminders, deviceNow: { device })
        await model.load()
        return model
    }

    func testWhatIsOnIsOnForADeviceWhoseClockIsBehind() async throws {
        let model = try await loadedGuide(guide(at: Self.device.addingTimeInterval(40)))

        XCTAssertEqual(model.rows[0].channel.programs.map { model.isOnAir($0) }, [true, false])
    }

    func testWhatIsOnIsOnForADeviceWhoseClockIsAhead() async throws {
        let model = try await loadedGuide(guide(at: Self.device.addingTimeInterval(-40), endsIn: 20))

        XCTAssertEqual(model.rows[0].channel.programs.map { model.isOnAir($0) }, [true, false])
    }

    func testRemindersGoByTheGuidesClock() async throws {
        _ = try await loadedGuide(guide(at: Self.device.addingTimeInterval(40)))

        XCTAssertEqual(reminders.time(at: Self.device), Self.device.addingTimeInterval(40))
    }

    /// With nothing on, the first programme to come says nothing of the time.
    func testAGuideWithNothingOnLeavesTheDevicesClock() async throws {
        let model = try await loadedGuide(guide(at: Self.device.addingTimeInterval(40), isOn: false))

        XCTAssertEqual(model.now, Self.device)
        XCTAssertEqual(model.rows[0].channel.programs.map { model.isOnAir($0) }, [false, false])
    }

    func testASlowAnswerIsNoClockError() {
        let clock = ServerClock(
            serverTime: Self.device.addingTimeInterval(1), askedAt: Self.device, answeredAt: Self.device.addingTimeInterval(12)
        )

        XCTAssertEqual(clock.isAhead, 0)
    }

    /// Forty seconds behind, and the answer took twelve: what was on when the
    /// server made the guide is on when it arrives.
    func testASlowAnswerToADeviceBehindStillHasWhatIsOn() {
        let made = Self.device.addingTimeInterval(41)
        let answeredAt = Self.device.addingTimeInterval(12)

        let clock = ServerClock(serverTime: made, askedAt: Self.device, answeredAt: answeredAt)

        XCTAssertGreaterThanOrEqual(clock.time(at: answeredAt), made)
        XCTAssertLessThanOrEqual(clock.time(at: answeredAt), made.addingTimeInterval(12))
    }

    func testAClockThatIsHoursOffIsPutRightToo() async throws {
        let model = try await loadedGuide(guide(at: Self.device.addingTimeInterval(3 * 3600)))

        XCTAssertEqual(model.rows[0].channel.programs.map { model.isOnAir($0) }, [true, false])
    }

    // MARK: Home's row

    /// Two minutes of the programme are left on the server. A device a minute
    /// behind would say three, and leave it on screen a minute after its end.
    func testHomeCountsTheMinutesLeftByTheServersClock() async throws {
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        defer { JellyfinClient.testURLProtocolClasses = [] }
        let device = Self.device
        let server = device.addingTimeInterval(60)
        func utc(_ date: Date) -> String { date.formatted(.iso8601) }
        JellyfinRouteStub.routes["GET /VirtualChannels"] = (200, #"[{"Id":"c1","Name":"Movies","TimeZoneId":"UTC","DaypartCount":1}]"#)
        JellyfinRouteStub.routes["GET /VirtualChannels/c1/NowPlaying"] = (200, """
            {"ItemId":"i1","StartPositionSeconds":600,"StartUtc":"\(utc(server.addingTimeInterval(-600)))","EndUtc":"\(utc(server.addingTimeInterval(120)))"}
            """)
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "t", userId: "u1")
        let model = ChannelsViewModel(client: client, capabilities: { .jellyfin }, reminders: reminders, deviceNow: { device })

        await model.load()

        let card = try XCTUnwrap(model.cards.first)
        XCTAssertFalse(card.isOffAir)
        XCTAssertEqual(card.timeRemaining(at: device), "2m left")
        XCTAssertEqual(ChannelRefreshSchedule.wait(untilSoonestOf: model.cards.compactMap(\.endsAt), now: device), 121)
        XCTAssertEqual(reminders.time(at: device), server)
    }
}

/// The real guide of a device two minutes behind the server, on screen, read
/// and pressed the way VoiceOver does.
@MainActor
final class GuideViewClockTests: XCTestCase {
    private var window: UIWindow?
    private var savedServer: String?

    override func setUp() async throws {
        XCTAssertTrue(ScreenReader.isOn, "no way to read the guide")
        savedServer = UserDefaults.standard.string(forKey: "serverURL")
        UserDefaults.standard.set("http://clock.stub", forKey: "serverURL")
        JellyfinClient.testURLProtocolClasses = [AheadServer.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        await JellyfinClient.shared.configure(
            serverURL: try XCTUnwrap(URL(string: "http://clock.stub")), accessToken: "t", userId: "u1"
        )
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.clearCredentials()
        await JellyfinClient.shared.remakeSessionsForTesting()
        UserDefaults.standard.set(savedServer, forKey: "serverURL")
    }

    func testPickingWhatIsOnTunesIn() async throws {
        var tuned: [String] = []
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: GuideView(onTuneStation: { tuned.append($0) }))
        window.makeKeyAndVisible()
        self.window = window

        var programme: NSObject?
        for _ in 0..<100 {
            programme = ScreenReader.elements(in: window).first { $0.accessibilityLabel?.contains("Lighthouse") == true }
            if programme != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let lighthouse = try XCTUnwrap(programme, "the guide never came: \(ScreenReader.elements(in: window).map(\.accessibilityLabel))")

        XCTAssertEqual(lighthouse.accessibilityLabel?.contains("now airing"), true, lighthouse.accessibilityLabel ?? "")
        XCTAssertTrue(lighthouse.accessibilityActivate())
        XCTAssertEqual(tuned, ["c1"])
    }
}

@MainActor
private enum ScreenReader {
    /// SwiftUI describes its views only to a running assistive technology or UI
    /// test. This is the switch a UI test turns on.
    static let isOn: Bool = {
        guard let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let symbol = dlsym(library, "_AXSSetAutomationEnabled") else { return false }
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(1)
        return true
    }()

    static func elements(in object: NSObject) -> [NSObject] {
        if object.isAccessibilityElement, object.accessibilityLabel != nil { return [object] }
        let elements = object.accessibilityElements ?? (0..<max(0, min(object.accessibilityElementCount(), 1000)))
            .compactMap { object.accessibilityElement(at: $0) }
        let children = elements.isEmpty ? (object as? UIView)?.subviews ?? [] : elements
        return children.flatMap { ($0 as? NSObject).map(Self.elements(in:)) ?? [] }
    }
}

/// Answers the guide with a clock two minutes ahead of this one.
private final class AheadServer: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "clock.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let isGuide = url.path == "/VirtualChannels/Guide"
        guard let response = HTTPURLResponse(url: url, statusCode: isGuide ? 200 : 404, httpVersion: "HTTP/1.1", headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((isGuide ? ServerClockTests.guideJSON(at: Date().addingTimeInterval(120)) : "").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
