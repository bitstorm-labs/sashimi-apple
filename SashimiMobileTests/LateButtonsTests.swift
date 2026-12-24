import SwiftUI
import XCTest
@testable import SashimiMobile

/// No button of a title's page moves when the server answers: a finger on its
/// way down would land on another one (#1168). The pages are the real ones, on
/// screen, read the way VoiceOver reads them.
@MainActor
final class LateButtonsTests: XCTestCase {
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
        XCTAssertTrue(Self.describesViews, "no way to read the page's buttons")
        savedServer = UserDefaults.standard.string(forKey: "serverURL")
        UserDefaults.standard.set("http://late.stub", forKey: "serverURL")
        LateServer.reset()
        JellyfinClient.testURLProtocolClasses = [LateServer.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        await JellyfinClient.shared.configure(
            serverURL: try XCTUnwrap(URL(string: "http://late.stub")), accessToken: "t", userId: "u1"
        )
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        LateServer.answer()
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.clearCredentials()
        await JellyfinClient.shared.remakeSessionsForTesting()
        UserDefaults.standard.set(savedServer, forKey: "serverURL")
    }

    // MARK: Season page

    func testASeasonsButtonsAreThereFromTheStartAndStay() async throws {
        for layout in Self.layouts {
            LateServer.reset()
            let opening = try await open("Season", layout, until: Self.seasonButtons)
            XCTAssertEqual(opening.filter(\.isAvailable).map(\.name), ["Play"], "\(layout), opening")

            LateServer.answer()
            let loaded = try await buttons(once: "every button can be used") {
                $0.first?.label == "Resume S1·E4" && $0.allSatisfy(\.isAvailable)
            }
            assertSamePlaces(opening, loaded, "\(layout)")
        }
    }

    /// Each stays in its place, and VoiceOver says that it can't be used.
    func testAnEmptySeasonKeepsItsButtonsButOffersOnlySeries() async throws {
        for layout in Self.layouts {
            LateServer.reset()
            LateServer.isEmpty = true
            let opening = try await open("Season", layout, until: Self.seasonButtons)
            LateServer.answer()
            let loaded = try await buttons(once: "only Series can be used") {
                $0.filter(\.isAvailable).map(\.name) == ["Series"]
            }
            assertSamePlaces(opening, loaded, "\(layout)")
        }
    }

    // MARK: Series and movie pages

    func testAShowsTrailerAndStartOverComeInAfterTheOthers() async throws {
        for layout in Self.layouts {
            LateServer.reset()
            let opening = try await open("Series", layout, until: ["Play", "Shuffle", "Mark Watched", "Download", "More"])
            LateServer.answer()
            let loaded = try await buttons(once: "Start Over is there") {
                $0.contains { $0.name == "Start Over" } && $0.contains { $0.name == "Play Trailer" }
            }
            XCTAssertEqual(loaded.first?.label, "Resume S1:E4", "\(layout)")
            XCTAssertEqual(loaded.suffix(2).map(\.name), ["Play Trailer", "Start Over"], "\(layout)")
            assertSamePlaces(opening, loaded, "\(layout)")
        }
    }

    func testAMoviesTrailerComesInAfterTheOthers() async throws {
        for layout in Self.layouts {
            LateServer.reset()
            let opening = try await open("Movie", layout, until: ["Play", "Mark Watched", "More"])
            LateServer.answer()
            let loaded = try await buttons(once: "the trailer is there") { $0.contains { $0.name == "Play Trailer" } }
            XCTAssertEqual(loaded.last?.name, "Play Trailer", "\(layout)")
            assertSamePlaces(opening, loaded, "\(layout)")
        }
    }

    // MARK: Support

    private static let layouts: [AdaptiveDetailLayout] = [.phone, .pad]
    private static let seasonButtons = ["Play", "Mark Season Watched", "Download Season", "Series"]
    private static let rowButtons = seasonButtons
        + ["Shuffle", "Mark Watched", "Download", "Add to List", "More", "Play Trailer", "Start Over"]

    private struct Button: Equatable, CustomStringConvertible {
        let label: String
        let frame: CGRect
        let isAvailable: Bool
        /// Its label, whatever Play has to play.
        var name: String { label.hasPrefix("Play S") || label.hasPrefix("Resume") ? "Play" : label }
        var description: String { "\(label) at \(frame)\(isAvailable ? "" : ", unavailable")" }
    }

    /// Every button that was there is where it was, as wide as it was.
    private func assertSamePlaces(_ before: [Button], _ after: [Button], _ what: String, line: UInt = #line) {
        for button in before {
            guard let same = after.first(where: { $0.name == button.name }) else {
                XCTFail("\(what): \(button) has gone. Now: \(after)", line: line)
                continue
            }
            XCTAssertEqual(same.frame.minX, button.frame.minX, accuracy: 0.5, "\(what): \(button) moved: \(same)", line: line)
            XCTAssertEqual(same.frame.minY, button.frame.minY, accuracy: 0.5, "\(what): \(button) moved: \(same)", line: line)
            XCTAssertEqual(same.frame.width, button.frame.width, accuracy: 0.5, "\(what): \(button) changed: \(same)", line: line)
        }
    }

    private func open(_ type: String, _ layout: AdaptiveDetailLayout, until names: [String]) async throws -> [Button] {
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(LateServer.item(type, isFull: false).utf8))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window?.isHidden = true
        let window = UIWindow(windowScene: scene)
        window.frame = layout == .phone ? CGRect(x: 0, y: 0, width: 393, height: 852) : CGRect(x: 0, y: 0, width: 1024, height: 1366)
        window.rootViewController = UIHostingController(rootView: NavigationStack { Self.page(item, layout) })
        window.makeKeyAndVisible()
        self.window = window
        return try await buttons(once: "\(names) are there") { shown in names.allSatisfy { shown.map(\.name).contains($0) } }
    }

    @ViewBuilder
    private static func page(_ item: BaseItemDto, _ layout: AdaptiveDetailLayout) -> some View {
        switch (item.type, layout) {
        case (.season, _): MobileSeasonView(season: item, layout: layout)
        case (_, .phone): PhoneDetailView(item: item)
        case (_, .pad): MobileDetailView(item: item)
        }
    }

    /// The row's buttons from the left, line by line, once they are `ready`.
    private func buttons(once what: String, _ ready: ([Button]) -> Bool) async throws -> [Button] {
        var shown: [Button] = []
        for _ in 0..<100 {
            shown = window.map(rowButtons(in:)) ?? []
            if ready(shown) {
                // Whatever still moves has come to rest.
                try await Task.sleep(for: .milliseconds(500))
                return window.map(rowButtons(in:)) ?? []
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("10 seconds passed before: \(what). On screen: \(shown)")
        return shown
    }

    private func rowButtons(in window: UIWindow) -> [Button] {
        var found: [Button] = []
        func look(at object: NSObject) {
            if object.isAccessibilityElement, let label = object.accessibilityLabel {
                let traits = object.accessibilityTraits
                let button = Button(label: label, frame: object.accessibilityFrame, isAvailable: !traits.contains(.notEnabled))
                if Self.rowButtons.contains(button.name), !found.contains(button) { found.append(button) }
                return
            }
            let elements = object.accessibilityElements ?? (0..<max(0, min(object.accessibilityElementCount(), 1000)))
                .compactMap { object.accessibilityElement(at: $0) }
            let views = (object as? UIView)?.subviews ?? []
            for child in elements.isEmpty ? views : elements { (child as? NSObject).map(look) }
        }
        look(at: window)
        // The page's "Series" and "Download" words are in the row alone, so
        // reading order is place order.
        return found.sorted { abs($0.frame.midY - $1.frame.midY) > 10 ? $0.frame.midY < $1.frame.midY : $0.frame.minX < $1.frame.minX }
    }
}

/// A movie, and a show of one season whose fourth episode is half watched.
/// Its answers wait until the test lets them go.
private final class LateServer: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = (isOpen: false, isEmpty: false)
    private var isStopped = false

    static var isEmpty: Bool {
        get { lock.withLock { state.isEmpty } }
        set { lock.withLock { state.isEmpty = newValue } }
    }
    static func reset() { lock.withLock { state = (false, false) } }
    static func answer() { lock.withLock { state.isOpen = true } }

    /// Lists don't say whether there is a trailer; the full item does.
    static func item(_ type: String, isFull: Bool) -> String {
        let trailer = isFull ? #","LocalTrailerCount":1"# : ""
        switch type {
        case "Season": return #"{"Id":"season1","Name":"Season 1","Type":"Season","SeriesId":"s1","SeriesName":"Harbour","IndexNumber":1}"#
        case "Series": return #"{"Id":"s1","Name":"Harbour","Type":"Series","ProductionYear":2024\#(trailer)}"#
        default: return #"{"Id":"m1","Name":"Lighthouse","Type":"Movie","ProductionYear":2023\#(trailer)}"#
        }
    }

    private static func episode(_ number: Int) -> String {
        let position = number == 4 ? 6_000_000_000 : 0
        return #"{"Id":"e\#(number)","Name":"Part \#(number)","Type":"Episode","SeriesId":"s1","SeasonId":"season1","IndexNumber":\#(number),"ParentIndexNumber":1,"RunTimeTicks":12000000000,"UserData":{"Played":\#(number < 4),"PlaybackPositionTicks":\#(position)}}"#
    }

    private static func list(_ items: [String]) -> String {
        #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(items.count)}"#
    }

    private static func body(for path: String) -> String? {
        switch path {
        case "/Users/u1/Items/m1": return item("Movie", isFull: true)
        case "/Users/u1/Items/s1": return item("Series", isFull: true)
        case "/Users/u1/Items/season1": return item("Season", isFull: true)
        case "/Shows/NextUp": return list(isEmpty ? [] : [episode(4)])
        case "/Shows/s1/Seasons": return list(isEmpty ? [] : [item("Season", isFull: true)])
        case "/Shows/s1/Episodes": return list(isEmpty ? [] : (1...8).map(episode))
        default: return nil
        }
    }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "late.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { answerWhenOpen() }

    @objc private func answerWhenOpen() {
        guard !Self.lock.withLock({ isStopped }), let url = request.url else { return }
        guard Self.lock.withLock({ Self.state.isOpen }) else {
            // On the loading thread, whose run loop URLSession keeps going.
            perform(#selector(answerWhenOpen), with: nil, afterDelay: 0.05)
            return
        }
        let body = Self.body(for: url.path)
        guard let response = HTTPURLResponse(
            url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: nil
        ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { Self.lock.withLock { isStopped = true } }
}
