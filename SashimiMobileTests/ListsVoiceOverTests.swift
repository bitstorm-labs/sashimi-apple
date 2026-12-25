import SwiftUI
import XCTest
@testable import SashimiMobile

/// #943: a list, the downloads and Wrapped, read the way VoiceOver does.
@MainActor
final class ListsVoiceOverTests: XCTestCase {
    private var window: UIWindow?

    override func setUp() async throws {
        XCTAssertTrue(ScreenReader.isOn, "no way to read the page")
    }

    override func tearDown() async throws {
        Announcement.testObserver = nil
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private func show(_ page: some View) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: page)
        window.makeKeyAndVisible()
        self.window = window
        return window
    }

    /// The limit only ends a hang.
    private func wait(_ what: String, until isTrue: () -> Bool) async throws {
        for _ in 0..<600 where !isTrue() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(isTrue(), what)
    }

    private func film(_ number: Int) -> String {
        #"{"Id":"film\#(number)","Name":"Film \#(number)","Type":"Movie","ProductionYear":2026}"#
    }

    func testAListSaysWhichTitleIsShownAndWhatATapDoes() async throws {
        JellyfinRouteStub.reset()
        JellyfinRouteStub.routes = [
            "GET /Playlists/L": (200, #"{"OpenAccess":true,"Shares":[],"ItemIds":["film1","film2"]}"#),
            "GET /Playlists/L/Items": (200, #"{"Items":[\#(film(1)),\#(film(2))],"TotalRecordCount":2}"#)
        ]
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        await JellyfinClient.shared.configure(
            serverURL: try XCTUnwrap(URL(string: "http://lists.stub")), accessToken: "t", userId: "u1"
        )
        let list = SharedList(id: "L", name: "Rainy days", ownerId: "u2", isPublic: true, imageTag: nil)
        let page = try show(NavigationStack { MobileListDetailView(list: list) })
        func poster(_ number: Int) -> NSObject? {
            ScreenReader.elements(in: page).first { $0.accessibilityLabel == "Film \(number), Movie, from 2026" }
        }
        try await wait("the list has loaded") { poster(1) != nil && poster(2) != nil }
        XCTAssertTrue(try XCTUnwrap(poster(1)).accessibilityTraits.contains(.selected))
        XCTAssertFalse(try XCTUnwrap(poster(2)).accessibilityTraits.contains(.selected))
        XCTAssertEqual(poster(2)?.accessibilityHint, "Shows its details at the top of the page")

        XCTAssertTrue(try XCTUnwrap(poster(2)).accessibilityActivate())
        try await wait("the second is shown") { poster(2)?.accessibilityTraits.contains(.selected) == true }
        XCTAssertEqual(poster(2)?.accessibilityHint, "Opens its page")
        XCTAssertEqual(ScreenReader.unnamedButtons(in: page), [])

        window?.rootViewController = nil
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.clearCredentials()
        await JellyfinClient.shared.remakeSessionsForTesting()
        JellyfinRouteStub.reset()
    }

    func testANewTitleOnAListSaysSo() async throws {
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(film(1).utf8))
        let page = try show(Button {} label: { ListPosterCard(item: item, isNew: true) })
        try await wait("the poster is there") { !ScreenReader.elements(in: page).isEmpty }
        XCTAssertEqual(ScreenReader.elements(in: page).compactMap(\.accessibilityLabel), ["Film 1, Movie, from 2026, NEW"])
    }

    private func downloadRow(isEditing: Bool, isSelected: Bool = false) -> some View {
        let item = DownloadedItem(
            itemId: "ep", name: "The Keeper", itemType: .episode, quality: .high, serverID: "srv",
            seriesName: "Harbour", seasonNumber: 2, episodeNumber: 5, runTimeTicks: 52 * 60 * 10_000_000, seriesId: "show"
        )
        item.status = .completed
        item.totalBytes = 1_100_000_000
        return CompletedDownloadRow(
            item: item, isEpisode: true, watchState: DownloadWatchState(isPlayed: false, progress: 0.35),
            isEditing: isEditing, isSelected: isSelected, onPlay: {}
        )
    }

    func testADownloadIsOneSentenceAndAPlayButton() async throws {
        let page = try show(downloadRow(isEditing: false))
        try await wait("the row is there") { !ScreenReader.elements(in: page).isEmpty }
        let read = ScreenReader.elements(in: page).compactMap(\.accessibilityLabel)
        XCTAssertEqual(read.count, 2, "\(read)")
        XCTAssertTrue(read[0].hasPrefix("Season 2, Episode 5, The Keeper, 35% watched, "), "\(read)")
        XCTAssertTrue(read[0].contains("52 minutes"), "\(read)")
        XCTAssertTrue(read[1].hasPrefix("Play "), "\(read)")
    }

    func testWhileEditingADownloadIsOneThingToChoose() async throws {
        let page = try show(downloadRow(isEditing: true, isSelected: true))
        try await wait("the row is there") { !ScreenReader.elements(in: page).isEmpty }
        let all = ScreenReader.all(in: page)
        XCTAssertEqual(all.count, 1, "\(all.map(\.accessibilityLabel))")
        XCTAssertTrue(try XCTUnwrap(all.first).accessibilityTraits.isSuperset(of: [.button, .selected]))
    }

    func testWrappedSaysEachCardAndCloses() async throws {
        var said: [String] = []
        Announcement.testObserver = { said.append($0) }
        var isClosed = false
        let wrapped = try XCTUnwrap(WrappedDemo.wrapped("full"))
        let count = WrappedPolicy.cards(for: wrapped).count
        let page = try show(MobileWrappedStoryView(wrapped: wrapped, posters: [:]) { isClosed = true })
        func card() -> NSObject? {
            ScreenReader.elements(in: page).first { $0.accessibilityLabel?.contains(" of \(count)") == true }
        }
        try await wait("the first card is there") { card()?.accessibilityLabel?.hasSuffix("Item 1 of \(count)") == true }
        XCTAssertTrue(try XCTUnwrap(card()).accessibilityTraits.contains(.adjustable))
        card()?.accessibilityIncrement()
        try await wait("the second is said") { said.last?.hasSuffix("Item 2 of \(count)") == true }
        XCTAssertTrue(said.last?.hasPrefix("Time watched") == true, "\(said)")

        var target = card()
        while let current = target, !current.accessibilityPerformEscape() {
            target = (current as? UIAccessibilityElement)?.accessibilityContainer as? NSObject ?? (current as? UIView)?.superview
        }
        XCTAssertTrue(isClosed, "the go-back gesture closes it")
    }
}
