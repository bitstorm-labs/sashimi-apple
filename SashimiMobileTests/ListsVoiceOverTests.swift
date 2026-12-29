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

    private func show(_ page: some View) async throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        self.window = window
        try await ScreenReader.present(page, in: window)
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

    private func startServer(_ routes: [String: (Int, String)]) async throws {
        JellyfinRouteStub.reset()
        JellyfinRouteStub.routes = routes
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        await JellyfinClient.shared.configure(
            serverURL: try XCTUnwrap(URL(string: "http://lists.stub")), accessToken: "t", userId: "u1"
        )
    }

    private func stopServer() async {
        window?.rootViewController = nil
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.clearCredentials()
        await JellyfinClient.shared.remakeSessionsForTesting()
        JellyfinRouteStub.reset()
    }

    /// A folder opens at once, so it never says it shows details first.
    func testACollectionSaysWhichTitleIsShownAndWhatATapDoes() async throws {
        let folder = #"{"Id":"trips","Name":"Trips","Type":"Folder"}"#
        try await startServer([
            "GET /Users/u1/Items": (200, #"{"Items":[\#(folder),\#(film(1)),\#(film(2))],"TotalRecordCount":3}"#)
        ])
        let collection = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"c","Name":"Holidays","Type":"BoxSet"}"#.utf8))
        let page = try await show(NavigationStack { MobileContainerView(item: collection) })
        func poster(_ title: String) -> NSObject? {
            ScreenReader.elements(in: page).first { $0.accessibilityHint != nil && $0.accessibilityLabel?.hasPrefix(title) == true }
        }
        try await wait("the collection has loaded") { poster("Trips") != nil && poster("Film 1") != nil && poster("Film 2") != nil }
        XCTAssertEqual(poster("Trips")?.accessibilityHint, "Opens its page")
        XCTAssertTrue(try XCTUnwrap(poster("Film 1")).accessibilityTraits.contains(.selected))
        XCTAssertFalse(try XCTUnwrap(poster("Film 2")).accessibilityTraits.contains(.selected))
        XCTAssertEqual(poster("Film 2")?.accessibilityHint, "Shows its details at the top of the page")
        await stopServer()
    }

    func testAListSaysWhichTitleIsShownAndWhatATapDoes() async throws {
        try await startServer([
            "GET /Playlists/L": (200, #"{"OpenAccess":true,"Shares":[],"ItemIds":["film1","film2"]}"#),
            "GET /Playlists/L/Items": (200, #"{"Items":[\#(film(1)),\#(film(2))],"TotalRecordCount":2}"#)
        ])
        let list = SharedList(id: "L", name: "Rainy days", ownerId: "u2", isPublic: true, imageTag: nil)
        let page = try await show(NavigationStack { MobileListDetailView(list: list) })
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
        await stopServer()
    }

    func testANewTitleOnAListSaysSo() async throws {
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(film(1).utf8))
        let page = try await show(Button {} label: { ListPosterCard(item: item, isNew: true) })
        try await wait("the poster is there") { !ScreenReader.elements(in: page).isEmpty }
        XCTAssertEqual(ScreenReader.elements(in: page).compactMap(\.accessibilityLabel), ["Film 1, Movie, from 2026, NEW"])
    }

    private func downloadRow(isEditing: Bool, isSelected: Bool = false, onSelect: @escaping () -> Void = {}) -> some View {
        let item = DownloadedItem(
            itemId: "ep", name: "The Keeper", itemType: .episode, quality: .high, serverID: "srv",
            seriesName: "Harbour", seasonNumber: 2, episodeNumber: 5, runTimeTicks: 52 * 60 * 10_000_000, seriesId: "show"
        )
        item.status = .completed
        item.totalBytes = 1_100_000_000
        return CompletedDownloadRow(
            item: item, isEpisode: true, watchState: DownloadWatchState(isPlayed: false, progress: 0.35),
            isEditing: isEditing, isSelected: isSelected, onSelect: onSelect, onPlay: {}
        )
    }

    func testADownloadIsOneSentenceAndAPlayButton() async throws {
        let page = try await show(downloadRow(isEditing: false))
        try await wait("the row is there") { !ScreenReader.elements(in: page).isEmpty }
        let read = ScreenReader.elements(in: page).compactMap(\.accessibilityLabel)
        XCTAssertEqual(read.count, 2, "\(read)")
        XCTAssertTrue(read[0].hasPrefix("Season 2, Episode 5, The Keeper, 35% watched, "), "\(read)")
        XCTAssertTrue(read[0].contains("52 minutes"), "\(read)")
        XCTAssertTrue(read[1].hasPrefix("Play "), "\(read)")
    }

    func testWhileEditingADownloadIsOneThingToChoose() async throws {
        var presses = 0
        let page = try await show(downloadRow(isEditing: true, isSelected: true) { presses += 1 })
        try await wait("the row is there") { !ScreenReader.elements(in: page).isEmpty }
        let all = ScreenReader.all(in: page)
        XCTAssertEqual(all.count, 1, "\(all.map(\.accessibilityLabel))")
        XCTAssertTrue(try XCTUnwrap(all.first).accessibilityTraits.isSuperset(of: [.button, .selected]))
        XCTAssertTrue(try XCTUnwrap(all.first).accessibilityActivate())
        XCTAssertEqual(presses, 1)
    }

    func testAShowIsChosenWhileEditingAndFoldedOtherwise() async throws {
        let item = DownloadedItem(
            itemId: "ep", name: "The Keeper", itemType: .episode, quality: .high, serverID: "srv",
            seriesName: "Harbour", seasonNumber: 2, episodeNumber: 5, runTimeTicks: 1, seriesId: "show"
        )
        for isEditing in [true, false] {
            var pressed: [String] = []
            let page = try await show(DownloadShowHeader(
                episode: item, episodeCount: 3, watchedCount: 0, watchedBytes: 0, showsGoToShow: false,
                isEditing: isEditing, selectedCount: 0, isFolded: false,
                onFold: { pressed.append("fold") }, onSelect: { pressed.append("select") },
                onGoToShow: {}, onRemoveWatched: {}
            ))
            func title() -> NSObject? {
                ScreenReader.elements(in: page).first { $0.accessibilityLabel == "Harbour, 3 episodes" }
            }
            try await wait("the show is there") { title() != nil }
            XCTAssertTrue(try XCTUnwrap(title()).accessibilityActivate())
            XCTAssertEqual(pressed, [isEditing ? "select" : "fold"])
            window?.isHidden = true
        }
    }

    func testWrappedSaysEachCardAndCloses() async throws {
        var said: [String] = []
        Announcement.testObserver = { said.append($0) }
        var isClosed = false
        let wrapped = try XCTUnwrap(WrappedDemo.wrapped("full"))
        let count = WrappedPolicy.cards(for: wrapped).count
        let page = try await show(MobileWrappedStoryView(wrapped: wrapped, posters: [:]) { isClosed = true })
        func card() -> NSObject? {
            ScreenReader.elements(in: page).first { $0.accessibilityLabel?.contains(" of \(count)") == true }
        }
        try await wait("the first card is there") { card()?.accessibilityLabel?.hasSuffix("Item 1 of \(count)") == true }
        XCTAssertTrue(try XCTUnwrap(card()).accessibilityTraits.contains(.adjustable))
        card()?.accessibilityIncrement()
        try await wait("the second is said") { said.last?.hasSuffix("Item 2 of \(count)") == true }
        XCTAssertTrue(said.last?.hasPrefix("Time watched") == true, "\(said)")

        // From the card and from the button beside it, the way VoiceOver looks for it.
        for start in [card(), ScreenReader.elements(in: page).first { $0.accessibilityLabel == "Close" }] {
            isClosed = false
            var target = try XCTUnwrap(start) as NSObject?
            while let current = target, !current.accessibilityPerformEscape() {
                target = (current as? UIAccessibilityElement)?.accessibilityContainer as? NSObject ?? (current as? UIView)?.superview
            }
            XCTAssertTrue(isClosed, "the go-back gesture closes it from \(start?.accessibilityLabel ?? "")")
        }
    }
}
