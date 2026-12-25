import SwiftUI
import XCTest
@testable import Sashimi

/// #943: Home's rows and hero, on screen, read the way VoiceOver reads them.
@MainActor
final class HomeVoiceOverTests: XCTestCase {
    private var window: UIWindow?

    override func setUp() async throws {
        XCTAssertTrue(ScreenReader.isOn, "no way to read the page")
    }

    override func tearDown() async throws {
        Announcement.testObserver = nil
        ToastManager.shared.dismiss()
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private func item(_ json: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(json.utf8))
    }

    private func read(_ page: some View, until name: String) async throws -> (labels: [String], headings: [String]) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: page)
        window.makeKeyAndVisible()
        self.window = window
        func labels() -> [String] { ScreenReader.elements(in: window).compactMap(\.accessibilityLabel) }
        // The limit only ends a hang.
        for _ in 0..<600 where !labels().contains(where: { $0.contains(name) }) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(ScreenReader.unnamedButtons(in: window), [])
        return (labels(), ScreenReader.headings(in: window))
    }

    func testAListsPostersSayTheirBadges() async throws {
        let film = try item(#"""
        {"Id":"m1","Name":"Heat","Type":"Movie","ProductionYear":2026,"CommunityRating":8.2,
         "MediaStreams":[{"Index":0,"Type":"Video","Width":3840,"Height":2160}]}
        """#)
        let row = SubscribedListRow(
            list: SharedList(id: "l1", name: "Rainy days", ownerId: "u2", isPublic: true, imageTag: nil),
            ownerName: "Marge", contents: ListContents(entries: [film], items: [film]), seen: []
        )
        let page = try await read(SharedListHomeRow(row: row, onSelect: { _ in }, onOpenList: {}), until: "Heat")
        XCTAssertTrue(page.labels.contains("Heat, Movie, from 2026, NEW, 4K, TMDB rating 8.2"), "\(page.labels)")
        XCTAssertTrue(page.labels.contains("See All, \(row.title)"), "\(page.labels)")
        XCTAssertEqual(page.headings, ["\(row.title), 1 new"])
    }

    func testContinueWatchingIsSaidInWords() async throws {
        let episode = try item(#"""
        {"Id":"e1","Name":"Rain","Type":"Episode","SeriesName":"Weather","ParentIndexNumber":2,"IndexNumber":4,
         "RunTimeTicks":60000000000,"UserData":{"PlaybackPositionTicks":21000000000,"Played":false}}
        """#)
        let page = try await read(ContinueWatchingRow(items: [episode], onSelect: { _ in }), until: "Weather")
        XCTAssertTrue(page.labels.contains("Weather, Season 2, Episode 4, Rain, 1 hour, 5 minutes left, 35% watched"), "\(page.labels)")
        XCTAssertEqual(page.headings, ["Continue Watching"])
    }

    func testTheHeroSaysTheYearAsAYearAndNoGestureThatDoesNothing() async throws {
        let slides = try (1...2).map { HeroSlide.library(try item(#"{"Id":"m\#($0)","Name":"Film \#($0)","Type":"Movie","ProductionYear":2026}"#)) }
        let hero = HeroSection(slides: slides, libraryNames: [:], currentIndex: .constant(0), layout: .tv)
        let page = try await read(hero, until: "Film 1")
        XCTAssertEqual(page.labels, ["Film 1, Movie, from 2026, Item 1 of 2"])
    }

    func testAToastIsSaidOutLoud() {
        var said: [String] = []
        Announcement.testObserver = { said.append($0) }
        ToastManager.shared.show("Marked as watched", type: .success)
        XCTAssertEqual(said, ["Marked as watched"])
    }
}
