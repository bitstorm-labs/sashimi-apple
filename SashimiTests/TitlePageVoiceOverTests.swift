import SwiftUI
import XCTest
@testable import Sashimi

/// #943: the real Apple TV title pages, read the way VoiceOver does.
@MainActor
final class TitlePageVoiceOverTests: XCTestCase {
    private var window: UIWindow?
    private var savedServer: String?

    override func setUp() async throws {
        XCTAssertTrue(ScreenReader.isOn, "no way to read the page")
        savedServer = UserDefaults.standard.string(forKey: "serverURL")
        UserDefaults.standard.set("http://titles.stub", forKey: "serverURL")
        JellyfinRouteStub.reset()
        let people = #""People":[{"Id":"p1","Name":"Ada Quill","Role":"Keeper","Type":"Actor"}]"#
        let episodes = (1...4).map { """
        {"Id":"e\($0)","Name":"Part \($0)","Type":"Episode","SeriesId":"s1","SeriesName":"Harbour","SeasonId":"n1",
         "IndexNumber":\($0),"ParentIndexNumber":1,"RunTimeTicks":12000000000,"CommunityRating":7.8,"CriticRating":93,\(people),
         "UserData":{"Played":\($0 < 3),"PlaybackPositionTicks":\($0 == 3 ? 6_000_000_000 : 0)}}
        """ }
        let seasons = (1...2).map { #"{"Id":"n\#($0)","Name":"Season \#($0)","Type":"Season","SeriesId":"s1","IndexNumber":\#($0)}"# }
        JellyfinRouteStub.routes = [
            "GET /Users/u1/Items/s1": (200, #"{"Id":"s1","Name":"Harbour","Type":"Series","ProductionYear":2024,"CommunityRating":7.8,"CriticRating":93,\#(people)}"#),
            "GET /Users/u1/Items/e3": (200, episodes[2]),
            "GET /Shows/NextUp": (200, list([episodes[2]])),
            "GET /Shows/s1/Seasons": (200, list(seasons)),
            "GET /Shows/s1/Episodes": (200, list(episodes)),
            "POST /Items/e3/PlaybackInfo": (200, #"{"MediaSources":[{"Id":"f1","Name":"File","MediaStreams":[{"Type":"Video","Codec":"hevc","Index":0,"Width":3840,"Height":2160},{"Type":"Audio","Codec":"eac3","Index":1,"Channels":6}]}]}"#)
        ]
        JellyfinRouteStub.routes["GET /Items/e3/PlaybackInfo"] = JellyfinRouteStub.routes["POST /Items/e3/PlaybackInfo"]
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        await JellyfinClient.shared.configure(
            serverURL: try XCTUnwrap(URL(string: "http://titles.stub")), accessToken: "t", userId: "u1"
        )
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.clearCredentials()
        await JellyfinClient.shared.remakeSessionsForTesting()
        JellyfinRouteStub.reset()
        UserDefaults.standard.set(savedServer, forKey: "serverURL")
    }

    private func list(_ items: [String]) -> String {
        #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(items.count)}"#
    }

    private func item(_ json: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(json.utf8))
    }

    /// Everything VoiceOver stops on, once the page has all of `names` and the
    /// heading. A title waits up to three seconds for its logo.
    private func read(_ page: some View, until names: [String], heading: String? = nil) async throws -> [NSObject] {
        window?.isHidden = true
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        // Tall, so that the whole page is there to read.
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 3000)
        window.rootViewController = UIHostingController(rootView: page)
        window.makeKeyAndVisible()
        self.window = window
        func isRead() -> Bool {
            let all = ScreenReader.all(in: window)
            return names.allSatisfy { name in labels(all).contains { $0.contains(name) } } && heading.map(headings(all).contains) ?? true
        }
        // The limit only ends a hang.
        for _ in 0..<600 where !isRead() {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(ScreenReader.unnamedButtons(in: window), [])
        return ScreenReader.all(in: window)
    }

    private func labels(_ page: [NSObject]) -> [String] { page.compactMap(\.accessibilityLabel) }
    private func headings(_ page: [NSObject]) -> [String] {
        labels(page.filter { $0.accessibilityTraits.contains(.header) })
    }

    func testAShowsPage() async throws {
        let show = try item(#"{"Id":"s1","Name":"Harbour","Type":"Series"}"#)
        let page = try await read(MediaDetailView(item: show), until: ["Part 3", "Ada Quill", "TMDB"], heading: "Harbour")
        let read = labels(page)
        XCTAssertTrue(read.contains("Episode 1, Part 1, 20 minutes, watched"), "\(read)")
        XCTAssertTrue(read.contains("Episode 3, Part 3, 20 minutes, 50% watched, current episode"), "\(read)")
        XCTAssertTrue(read.contains("TMDB rating 7.8"), "\(read)")
        XCTAssertTrue(read.contains("Rotten Tomatoes 93%"), "\(read)")
        for (season, isChosen) in [("Season 1", true), ("Season 2", false)] {
            let tab = page.first { $0.accessibilityLabel == season }
            XCTAssertEqual(tab?.accessibilityTraits.contains(.selected), isChosen, season)
        }
        XCTAssertEqual(headings(page), ["Harbour", "Seasons", "Episodes", "Cast & Crew"])
    }

    func testAnEpisodesPage() async throws {
        let row = try item(#"{"Id":"e3","Name":"Part 3","Type":"Episode","SeriesId":"s1","SeriesName":"Harbour","IndexNumber":3,"ParentIndexNumber":1,"RunTimeTicks":12000000000}"#)
        let page = try await read(MediaDetailView(item: row), until: ["Dolby", "Part 4"], heading: "Season 1, Episode 3, Part 3")
        let read = labels(page)
        XCTAssertTrue(read.contains("Dolby Digital+ 5.1"), "\(read)")
        XCTAssertTrue(headings(page).contains("Season 1, Episode 3, Part 3"), "\(headings(page))")
        XCTAssertFalse(read.contains("S1:E3") || read.contains("\u{2022}"), "\(read)")
        XCTAssertTrue(read.contains("Mark Watched"), "\(read)")
    }

    func testAWatchedFilmOffersToTakeTheMarkAway() async throws {
        let film = #"{"Id":"m1","Name":"Lighthouse","Type":"Movie","UserData":{"Played":true}}"#
        JellyfinRouteStub.routes["GET /Users/u1/Items/m1"] = (200, film)
        let page = try await read(MediaDetailView(item: try item(film)), until: ["Lighthouse", "Play", "nwatched"])
        XCTAssertTrue(labels(page).contains("Mark as Unwatched"), "\(labels(page))")
    }

    func testAnEpisodeWithoutANumberIsNotEpisodeZero() async throws {
        let special = try item(#"{"Id":"x","Name":"Outtakes","Type":"Episode"}"#)
        let page = try await read(EpisodeCard(episode: special) {}, until: ["Outtakes"])
        XCTAssertEqual(labels(page), ["Outtakes"])
    }
}
