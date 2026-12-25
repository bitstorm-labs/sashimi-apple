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
            let loaded = try await buttons(once: "every button can be used", showing: "Status") {
                $0.first?.label == "Resume S1·E4" && $0.allSatisfy(\.isAvailable)
            }
            assertSamePlaces(opening, loaded, "\(layout)")
        }
    }

    /// Two lines on an iPhone, also when Play has more to say than it had room for.
    func testASeasonsButtonsShareTwoLinesOnAnIPhone() async throws {
        for width in [390, 402] as [CGFloat] {
            LateServer.reset()
            LateServer.isLongSeason = true
            let opening = try await open("Season", .phone, width: width, until: Self.seasonButtons)
            LateServer.answer()
            let loaded = try await buttons(once: "every button can be used", showing: "Status") {
                $0.first?.label == "Resume S1·E12" && $0.allSatisfy(\.isAvailable)
            }
            assertSamePlaces(opening, loaded, "\(width) points")
            guard loaded.count == 4 else { return XCTFail("\(width) points: \(loaded)") }
            XCTAssertEqual(loaded[0].frame.midY, loaded[1].frame.midY, accuracy: 1, "\(width) points: \(loaded)")
            XCTAssertEqual(loaded[2].frame.midY, loaded[3].frame.midY, accuracy: 1, "\(width) points: \(loaded)")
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

    /// The mark needs only the season, so it works again once the server does.
    func testASeasonWhoseEpisodesDidNotLoadCanStillBeMarkedWatched() async throws {
        for layout in Self.layouts {
            LateServer.reset()
            LateServer.hasNoEpisodeList = true
            let opening = try await open("Season", layout, until: Self.seasonButtons)
            LateServer.answer()
            let loaded = try await buttons(once: "the season can be marked") {
                $0.contains { $0.name == "Mark Season Watched" && $0.isAvailable }
            }
            XCTAssertEqual(loaded.first { $0.name == "Download Season" }?.isAvailable, false, "\(layout)")
            assertSamePlaces(opening, loaded, "\(layout)")
        }
    }

    // MARK: Series, movie and episode pages

    func testAShowsTrailerAndStartOverComeInAfterTheOthers() async throws {
        for layout in Self.layouts {
            LateServer.reset()
            let opening = try await open("Series", layout, until: ["Play", "Shuffle", "Mark Watched", "Download", "More"])
            LateServer.answer()
            let loaded = try await buttons(once: "Start Over is there", showing: "Status") {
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
            let loaded = try await buttons(once: "the trailer is there", showing: "4K") { $0.contains { $0.name == "Play Trailer" } }
            XCTAssertEqual(loaded.last?.name, "Play Trailer", "\(layout)")
            assertSamePlaces(opening, loaded, "\(layout)")
        }
    }

    /// Its progress is in the row it was opened from, the trailer isn't: Start
    /// Over waits, or the trailer would push it along.
    func testAHalfWatchedMoviesStartOverComesInAfterTheTrailer() async throws {
        for layout in Self.layouts {
            LateServer.reset()
            let opening = try await open("HalfWatchedMovie", layout, until: ["Play", "Mark Watched", "More"])
            XCTAssertEqual(opening.first?.label, "Resume", "\(layout), opening")
            LateServer.answer()
            let loaded = try await buttons(once: "the trailer and Start Over are there") {
                $0.contains { $0.name == "Start Over" } && $0.contains { $0.name == "Play Trailer" }
            }
            XCTAssertEqual(loaded.suffix(2).map(\.name), ["Play Trailer", "Start Over"], "\(layout)")
            assertSamePlaces(opening, loaded, "\(layout)")
        }
    }

    /// Its row didn't know yet that it is half watched.
    func testAnEpisodesStartOverComesInAfterTheOthers() async throws {
        for layout in Self.layouts {
            LateServer.reset()
            let opening = try await open("Episode", layout, until: ["Play", "Mark Watched", "More"])
            XCTAssertEqual(opening.first?.label, "Play", "\(layout), opening")
            LateServer.answer()
            let loaded = try await buttons(once: "Start Over is there", showing: "Status") { $0.contains { $0.name == "Start Over" } }
            XCTAssertEqual(loaded.first?.label, "Resume", "\(layout)")
            XCTAssertEqual(loaded.last?.name, "Start Over", "\(layout)")
            assertSamePlaces(opening, loaded, "\(layout)")
        }
    }

    /// None past the edge, in a narrow iPad window neither.
    func testEveryButtonIsOnScreenOnAnIPhoneAndInANarrowWindow() async throws {
        let windows: [(AdaptiveDetailLayout, CGFloat)] = [(.phone, 390), (.phone, 402), (.pad, 400)]
        let pages = ["Series": ["Play Trailer", "Start Over"], "HalfWatchedMovie": ["Play Trailer", "Start Over"], "Episode": ["Start Over"]]
        for (layout, width) in windows {
            for (type, late) in pages {
                let what = "\(type), \(layout), \(width) points"
                LateServer.reset()
                let opening = try await open(type, layout, width: width, until: ["Play", "Mark Watched", "Download", "More"])
                LateServer.answer()
                let loaded = try await buttons(once: "\(late) are there") { shown in
                    late.allSatisfy { shown.map(\.name).contains($0) }
                }
                XCTAssertEqual(loaded.suffix(late.count).map(\.name), late, what)
                assertSamePlaces(opening, loaded, what)
                for button in opening + loaded {
                    XCTAssertGreaterThanOrEqual(button.frame.minX, 15.5, "\(what): \(button)")
                    XCTAssertLessThanOrEqual(button.frame.maxX, width - 15.5, "\(what): \(button)")
                }
            }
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

    /// Every button that was there is where it was, as wide as it was, in a
    /// row that starts at the page's left edge.
    private func assertSamePlaces(_ before: [Button], _ after: [Button], _ what: String, line: UInt = #line) {
        XCTAssertEqual(before.first?.frame.minX ?? 0, 16, accuracy: 0.5, "\(what): not at the left edge: \(before)", line: line)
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

    private func open(
        _ type: String, _ layout: AdaptiveDetailLayout, width: CGFloat? = nil, until names: [String]
    ) async throws -> [Button] {
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(LateServer.item(type, isFull: false).utf8))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window?.isHidden = true
        let window = UIWindow(windowScene: scene)
        window.frame = layout == .phone ? CGRect(x: 0, y: 0, width: width ?? 393, height: 852) : CGRect(x: 0, y: 0, width: width ?? 1024, height: 1366)
        window.rootViewController = UIHostingController(rootView: NavigationStack { Self.page(item, layout) })
        window.makeKeyAndVisible()
        self.window = window
        // An iPhone Duo keeps 84 points free beside the page: it gets them on
        // top, so that it is as wide as on the iPhone or iPad it stands for.
        let pageWidth = window.frame.width
        window.frame.size.width += window.safeAreaInsets.left + window.safeAreaInsets.right
        window.layoutIfNeeded()
        XCTAssertEqual(window.safeAreaLayoutGuide.layoutFrame.width, pageWidth, accuracy: 0.5, "not the page's width")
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

    /// The row's buttons from the left, line by line, once they are `ready`
    /// and the badge that starts with `badge` is on screen.
    private func buttons(once what: String, showing badge: String = "", _ ready: ([Button]) -> Bool) async throws -> [Button] {
        var shown: [Button] = []
        for _ in 0..<100 {
            shown = window.map(rowButtons(in:)) ?? []
            if ready(shown), badge.isEmpty || window.map({ labels(in: $0).contains { $0.hasPrefix(badge) } }) == true {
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
        for element in elements(in: window) {
            let isAvailable = !element.accessibilityTraits.contains(.notEnabled)
            let button = Button(label: element.accessibilityLabel ?? "", frame: element.accessibilityFrame, isAvailable: isAvailable)
            if Self.rowButtons.contains(button.name), !found.contains(button) { found.append(button) }
        }
        // The page's "Series" and "Download" words are in the row alone, so
        // reading order is place order.
        return found.sorted { abs($0.frame.midY - $1.frame.midY) > 10 ? $0.frame.midY < $1.frame.midY : $0.frame.minX < $1.frame.minX }
    }

    private func labels(in window: UIWindow) -> [String] { elements(in: window).compactMap(\.accessibilityLabel) }

    private func elements(in window: UIWindow) -> [NSObject] {
        var found: [NSObject] = []
        func look(at object: NSObject) {
            if object.isAccessibilityElement, object.accessibilityLabel != nil {
                found.append(object)
                return
            }
            let elements = object.accessibilityElements ?? (0..<max(0, min(object.accessibilityElementCount(), 1000)))
                .compactMap { object.accessibilityElement(at: $0) }
            let views = (object as? UIView)?.subviews ?? []
            for child in elements.isEmpty ? views : elements { (child as? NSObject).map(look) }
        }
        look(at: window)
        return found
    }
}

/// A movie, and a show of one season whose fourth episode is half watched.
/// Its answers wait until the test lets them go.
private final class LateServer: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = (isOpen: false, isEmpty: false, hasNoEpisodeList: false, isLongSeason: false)
    private var isStopped = false

    static var isEmpty: Bool {
        get { lock.withLock { state.isEmpty } }
        set { lock.withLock { state.isEmpty = newValue } }
    }
    static var hasNoEpisodeList: Bool {
        get { lock.withLock { state.hasNoEpisodeList } }
        set { lock.withLock { state.hasNoEpisodeList = newValue } }
    }
    /// Fourteen episodes, with the twelfth half watched instead of the fourth.
    static var isLongSeason: Bool {
        get { lock.withLock { state.isLongSeason } }
        set { lock.withLock { state.isLongSeason = newValue } }
    }
    static func reset() { lock.withLock { state = (false, false, false, false) } }
    static func answer() { lock.withLock { state.isOpen = true } }

    /// Lists don't say whether there is a trailer, or a show's status here;
    /// the full item does. What the media badges show comes last of all.
    static func item(_ type: String, isFull: Bool) -> String {
        let trailer = isFull ? #","LocalTrailerCount":1"# : ""
        switch type {
        case "Season": return #"{"Id":"season1","Name":"Season 1","Type":"Season","SeriesId":"s1","SeriesName":"Harbour","IndexNumber":1}"#
        case "Series": return #"{"Id":"s1","Name":"Harbour","Type":"Series","ProductionYear":2024\#(isFull ? #","Status":"Continuing","OfficialRating":"TV-14""# : "")\#(trailer)}"#
        case "Episode": return isFull ? episode(4)
            : #"{"Id":"e4","Name":"Part 4","Type":"Episode","SeriesId":"s1","SeasonId":"season1","IndexNumber":4,"ParentIndexNumber":1,"RunTimeTicks":12000000000}"#
        case "HalfWatchedMovie":
            return #"{"Id":"m2","Name":"Lighthouse","Type":"Movie","RunTimeTicks":12000000000,"UserData":{"Played":false,"PlaybackPositionTicks":6000000000}\#(trailer)}"#
        default: return #"{"Id":"m1","Name":"Lighthouse","Type":"Movie","ProductionYear":2023\#(trailer)}"#
        }
    }

    private static func episode(_ number: Int) -> String {
        let current = isLongSeason ? 12 : 4
        let position = number == current ? 6_000_000_000 : 0
        return #"{"Id":"e\#(number)","Name":"Part \#(number)","Type":"Episode","SeriesId":"s1","SeasonId":"season1","IndexNumber":\#(number),"ParentIndexNumber":1,"RunTimeTicks":12000000000,"UserData":{"Played":\#(number < current),"PlaybackPositionTicks":\#(position)}}"#
    }

    private static let media = #"{"MediaSources":[{"Id":"f1","Name":"File","MediaStreams":[{"Type":"Video","Codec":"hevc","Index":0,"Width":3840,"Height":2160}]}]}"#

    private static func list(_ items: [String]) -> String {
        #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(items.count)}"#
    }

    private static func body(for path: String) -> String? {
        switch path {
        case "/Users/u1/Items/m1": return item("Movie", isFull: true)
        case "/Users/u1/Items/m2": return item("HalfWatchedMovie", isFull: true)
        case "/Users/u1/Items/e4": return item("Episode", isFull: true)
        case "/Users/u1/Items/s1": return item("Series", isFull: true)
        case "/Users/u1/Items/season1": return item("Season", isFull: true)
        case "/Shows/NextUp": return list(isEmpty ? [] : [episode(4)])
        case "/Shows/s1/Seasons": return list(isEmpty ? [] : [item("Season", isFull: true)])
        case "/Items/m1/PlaybackInfo", "/Items/m2/PlaybackInfo", "/Items/e4/PlaybackInfo": return media
        case "/Shows/s1/Episodes" where hasNoEpisodeList: return nil
        case "/Shows/s1/Episodes": return list(isEmpty ? [] : (1...(isLongSeason ? 14 : 8)).map(episode))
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
