import SwiftUI
import XCTest
@testable import SashimiMobile

/// The real guide of a device two minutes behind the server, on screen, read
/// and pressed the way VoiceOver does: what is on is on, and tunes in (#1198).
@MainActor
final class GuideClockTests: XCTestCase {
    private var window: UIWindow?
    private var savedServer: String?

    /// SwiftUI describes its views only to a running assistive technology or UI
    /// test. This is the switch a UI test turns on.
    private static let describesViews: Bool = {
        guard let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let symbol = dlsym(library, "_AXSSetAutomationEnabled") else { return false }
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(1)
        return true
    }()

    override func setUp() async throws {
        XCTAssertTrue(Self.describesViews, "no way to read the guide")
        savedServer = UserDefaults.standard.string(forKey: "serverURL")
        UserDefaults.standard.set("http://clock.stub", forKey: "serverURL")
        AheadServer.forgetTunes()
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
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1024, height: 1366)
        window.rootViewController = UIHostingController(rootView: MobileGuideView())
        window.makeKeyAndVisible()
        self.window = window

        try await wait(for: "the guide") { self.programme("Lighthouse") != nil }
        let lighthouse = try XCTUnwrap(programme("Lighthouse"))
        XCTAssertEqual(lighthouse.accessibilityLabel?.contains("now airing"), true, lighthouse.accessibilityLabel ?? "")

        XCTAssertTrue(lighthouse.accessibilityActivate())
        try await wait(for: "the channel to be tuned to") { AheadServer.tunes > 0 }
    }

    // MARK: Support

    private func wait(for what: String, _ isThere: () -> Bool) async throws {
        for _ in 0..<100 {
            if isThere() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("10 seconds passed before: \(what). On screen: \(window.map(elements(in:))?.compactMap(\.accessibilityLabel) ?? [])")
    }

    private func programme(_ title: String) -> NSObject? {
        window.map(elements(in:))?.first { $0.accessibilityLabel?.contains(title) == true }
    }

    private func elements(in object: NSObject) -> [NSObject] {
        if object.isAccessibilityElement, object.accessibilityLabel != nil { return [object] }
        let elements = object.accessibilityElements ?? (0..<max(0, min(object.accessibilityElementCount(), 1000)))
            .compactMap { object.accessibilityElement(at: $0) }
        let children = elements.isEmpty ? (object as? UIView)?.subviews ?? [] : elements
        return children.flatMap { ($0 as? NSObject).map(self.elements(in:)) ?? [] }
    }
}

/// Answers the guide with a clock two minutes ahead of this one, and counts
/// how often it is asked what to play. It has nothing to: no player opens.
private final class AheadServer: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var asked = 0

    static var tunes: Int { lock.withLock { asked } }
    static func forgetTunes() { lock.withLock { asked = 0 } }

    private static func guide() -> String {
        func utc(_ date: Date) -> String { date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
        let now = Date().addingTimeInterval(120)
        let end = now.addingTimeInterval(1200)
        let first = #"{"ItemId":"i1","Name":"Lighthouse","Type":"Movie","StartUtc":"\#(utc(now))","EndUtc":"\#(utc(end))","StartPositionSeconds":600}"#
        let second = #"{"ItemId":"i2","Name":"Harbour","Type":"Movie","StartUtc":"\#(utc(end))","EndUtc":"\#(utc(end.addingTimeInterval(3600)))","StartPositionSeconds":0}"#
        return #"[{"Id":"c1","Name":"Movies","Programs":[\#(first),\#(second)]}]"#
    }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "clock.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        if url.path == "/VirtualChannels/c1/NowPlaying" { Self.lock.withLock { Self.asked += 1 } }
        let body = url.path == "/VirtualChannels/Guide" ? Self.guide() : nil
        guard let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
