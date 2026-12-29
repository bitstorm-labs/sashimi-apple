import SwiftUI
import XCTest
@testable import SashimiMobile

/// #943: the real Home, on screen, read the way VoiceOver reads it.
@MainActor
final class HomeVoiceOverTests: XCTestCase {
    private var window: UIWindow?
    private var savedServer: String?
    private var savedRows: [HomeRowConfig] = []
    /// Home saves the stub's library under these; the next test would start with it.
    private let rowKeys = ["homeRowOrder", "homeRowOrder.unlisted"]
    private var savedRowData: [Any?] = []
    private var said: [String] = []

    override func setUp() async throws {
        XCTAssertTrue(ScreenReader.isOn, "no way to read the page")
        savedServer = UserDefaults.standard.string(forKey: "serverURL")
        savedRows = HomeRowSettings.shared.rows
        savedRowData = rowKeys.map { UserDefaults.standard.object(forKey: $0) }
        UserDefaults.standard.set("http://home.stub", forKey: "serverURL")
        JellyfinRouteStub.reset()
        let films = (1...7).map { """
        {"Id":"film\($0)","Name":"Film \($0)","Type":"Movie","ProductionYear":2026,"CommunityRating":8.2,
         "MediaStreams":[{"Index":0,"Type":"Video","Width":3840,"Height":2160}],"UserData":{"Played":true}}
        """ }.joined(separator: ",")
        let episode = #"""
        {"Id":"e1","Name":"Rain","Type":"Episode","SeriesName":"Weather","SeriesId":"s1","ParentIndexNumber":2,"IndexNumber":4,
         "RunTimeTicks":60000000000,"UserData":{"PlaybackPositionTicks":21000000000,"Played":false}}
        """#
        JellyfinRouteStub.routes = [
            "GET /Users/u1/Views": (200, #"{"Items":[{"Id":"l1","Name":"Films","CollectionType":"movies"}]}"#),
            "GET /Users/u1/Items": (200, #"{"Items":[\#(films)],"TotalRecordCount":7}"#),
            "GET /Users/u1/Items/Latest": (200, "[\(films)]"),
            "GET /Shows/NextUp": (200, #"{"Items":[],"TotalRecordCount":0}"#),
            "GET /Users/u1/Items/Resume": (200, #"{"Items":[\#(episode)],"TotalRecordCount":1}"#)
        ]
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        await JellyfinClient.shared.configure(
            serverURL: try XCTUnwrap(URL(string: "http://home.stub")), accessToken: "t", userId: "u1"
        )
        Announcement.testObserver = { [weak self] in self?.said.append($0) }
    }

    override func tearDown() async throws {
        Announcement.testObserver = nil
        DownloadManager.shared.toastMessage = nil
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        HomeRowSettings.shared.rows = savedRows
        for (key, value) in zip(rowKeys, savedRowData) { UserDefaults.standard.set(value, forKey: key) }
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.clearCredentials()
        await JellyfinClient.shared.remakeSessionsForTesting()
        JellyfinRouteStub.reset()
        UserDefaults.standard.set(savedServer, forKey: "serverURL")
    }

    private func show(_ page: some View) async throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        self.window = window
        try await ScreenReader.present(page, in: window)
        return window
    }

    private func labels(_ window: UIWindow) -> [String] {
        ScreenReader.elements(in: window).compactMap(\.accessibilityLabel)
    }

    /// The limit only ends a hang.
    private func wait(_ what: String, until isTrue: () -> Bool) async throws {
        for _ in 0..<600 where !isTrue() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(isTrue(), what)
    }

    func testEachCardIsOneSentenceWithItsNameFirst() async throws {
        let home = try await show(NavigationStack { PhoneHomeView() })
        try await wait("Home has loaded") {
            let labels = self.labels(home)
            return labels.contains { $0.contains("Weather") } && labels.contains { $0.contains("Film 1") }
        }
        let read = labels(home)

        XCTAssertEqual(read.filter { $0.contains("Weather") || $0.contains("Rain") || $0.contains("left") },
                       ["Weather, Season 2, Episode 4, Rain, 1 hour, 5 minutes left, 35% watched"], "\(read)")
        XCTAssertEqual(read.filter { $0.contains("Film 1") }, ["Film 1, Movie, from 2026, watched, 4K, TMDB rating 8.2"], "\(read)")
        XCTAssertTrue(read.contains("See All, Recently Added Films"), "\(read)")
        let headings = ScreenReader.headings(in: home)
        XCTAssertTrue(headings.contains("Continue Watching"), "\(headings)")
        XCTAssertTrue(headings.contains("Recently Added Films"), "\(headings)")
        XCTAssertEqual(ScreenReader.unnamedButtons(in: home), [])
    }

    /// The page behind the open side menu could still be wandered into.
    func testTheOpenSideMenuKeepsVoiceOverUntilItIsClosed() async throws {
        let page = try await show(MainNavigationView())
        func menuButton(_ name: String) -> NSObject? {
            ScreenReader.elements(in: page).first { $0.accessibilityLabel == name && $0.accessibilityFrame.width < 400 }
        }
        try await wait("Home has loaded") { self.labels(page).contains { $0.contains("Film 1") } }
        XCTAssertTrue(try XCTUnwrap(menuButton("Open menu")).accessibilityActivate())
        try await wait("the menu is open, and the page behind it is out of reach") {
            menuButton("Close menu") != nil && !self.labels(page).contains { $0.contains("Film 1") }
        }

        // The "go back" gesture goes to the element, then to what it is in.
        var target = menuButton("Close menu")
        while let current = target, !current.accessibilityPerformEscape() {
            target = (current as? UIAccessibilityElement)?.accessibilityContainer as? NSObject ?? (current as? UIView)?.superview
        }
        try await wait("the menu is closed") { menuButton("Open menu") != nil }
        XCTAssertTrue(labels(page).contains { $0.contains("Film 1") })
    }

    func testSearchSaysWhatItFound() async throws {
        XCTAssertTrue(SessionManager.shared.servers.isEmpty, "another test left a server behind")
        _ = try await show(MobileSearchView(query: .constant("heat")))
        try await wait("the outcome is said") { !self.said.isEmpty }
        XCTAssertEqual(said, ["No results found for \"heat\""])
    }

    func testShortMessagesAreSaidOutLoud() async throws {
        let film = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"m1","Name":"Heat","Type":"Movie"}"#.utf8))
        let model = HomeViewModel()
        let page = try await show(Color.black.continueWatchingRemovalToast(model).downloadToast {})
        page.layoutIfNeeded()

        let notice = ContinueWatchingRemovalNotice.failed(film)
        model.removalNotice = notice
        try await wait("the removal is said") { self.said.contains(notice.message) }
        DownloadManager.shared.toastMessage = "Downloading 6 episodes"
        try await wait("the download is said") { self.said.contains("Downloading 6 episodes") }
        XCTAssertEqual(said, [notice.message, "Downloading 6 episodes"], "each once")
        DownloadManager.shared.toastMessage = "Downloading 6 episodes"
        try await wait("the same again is said again") { self.said.count == 3 }
    }

    /// A second message used to be taken down by the first one's timer.
    func testAListMessageIsSaidAndANewOneStays() async throws {
        let model = ListMessageModel()
        let page = try await show(ListMessageHost(model: model))
        page.layoutIfNeeded()
        model.message.text = "Renamed"
        try await wait("the first is said") { self.said == ["Renamed"] }
        try await wait("the first is on screen") { self.labels(page).contains("Renamed") }
        model.message.text = "Now public"
        try await wait("the second is said") { self.said == ["Renamed", "Now public"] }
        try await wait("the second is on screen") { self.labels(page).contains("Now public") }
        // A second title added to the same list, say.
        model.message.text = "Now public"
        try await wait("the same again is said again") { self.said == ["Renamed", "Now public", "Now public"] }
    }
}

private final class ListMessageModel: ObservableObject {
    @Published var message = ListMessage.Value()
}

private struct ListMessageHost: View {
    @ObservedObject var model: ListMessageModel
    var body: some View { Color.black.listMessage($model.message) }
}
