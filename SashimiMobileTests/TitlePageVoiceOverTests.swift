import SwiftUI
import XCTest
@testable import SashimiMobile

/// #943: the real title pages of iPhone and iPad, read the way VoiceOver does.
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
    private func read(_ page: some View, width: CGFloat, until names: [String], heading: String? = nil) async throws -> [NSObject] {
        window?.isHidden = true
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        // Tall, so that the whole page is there to read.
        window.frame = CGRect(x: 0, y: 0, width: width, height: 2400)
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

    private func open(_ json: String, _ layout: AdaptiveDetailLayout, until names: [String], heading: String? = nil) async throws -> [NSObject] {
        let item = try item(json)
        let page = NavigationStack {
            if layout == .phone { PhoneDetailView(item: item) } else { MobileDetailView(item: item) }
        }
        return try await read(page, width: layout == .phone ? 402 : 1024, until: names, heading: heading)
    }

    func testAShowsPage() async throws {
        for layout in [AdaptiveDetailLayout.phone, .pad] {
            let page = try await open(#"{"Id":"s1","Name":"Harbour","Type":"Series"}"#, layout, until: ["Part 3", "Ada Quill", "TMDB"], heading: "Harbour")
            let read = labels(page)

            XCTAssertEqual(read.filter { $0.contains("Part 1") }, ["Episode 1, Part 1, 20 minutes, watched"], "\(layout): \(read)")
            XCTAssertEqual(read.filter { $0.contains("Part 3") }, ["Episode 3, Part 3, 20 minutes, 50% watched, current episode"], "\(layout): \(read)")
            XCTAssertTrue(read.contains("TMDB rating 7.8"), "\(layout): \(read)")
            XCTAssertTrue(read.contains("Rotten Tomatoes 93%"), "\(layout): \(read)")
            for (season, isChosen) in [("Season 1", true), ("Season 2", false)] {
                let tab = page.first { $0.accessibilityLabel == season }
                XCTAssertEqual(tab?.accessibilityTraits.contains(.selected), isChosen, "\(layout): \(season)")
            }
            XCTAssertEqual(headings(page), ["Harbour", "Episodes", "Cast & Crew"], "\(layout)")
        }
    }

    func testAnEpisodesPage() async throws {
        let row = #"{"Id":"e3","Name":"Part 3","Type":"Episode","SeriesId":"s1","SeriesName":"Harbour","IndexNumber":3,"ParentIndexNumber":1,"RunTimeTicks":12000000000,"UserData":{"Played":true}}"#
        for layout in [AdaptiveDetailLayout.phone, .pad] {
            let page = try await open(row, layout, until: ["Dolby", "Part 4"], heading: "Season 1, Episode 3, Part 3")
            let read = labels(page)
            XCTAssertTrue(read.contains("Dolby Digital+ 5.1"), "\(layout): \(read)")
            XCTAssertTrue(headings(page).contains("Season 1, Episode 3, Part 3"), "\(layout): \(headings(page))")
            XCTAssertFalse(read.contains("S1:E3") || read.contains("\u{2022}"), "\(layout): \(read)")
            XCTAssertEqual(read.filter { $0.contains("Ends at") }.count, 1, "\(layout): \(read)")
            XCTAssertTrue(read.contains { $0.contains("Ends at") && $0.contains("20 min") }, "\(layout), one line, one stop: \(read)")
        }
    }

    func testWatchedSaysWhatPressingItDoes() async throws {
        let film = #"{"Id":"m1","Name":"Lighthouse","Type":"Movie","UserData":{"Played":true}}"#
        JellyfinRouteStub.routes["GET /Users/u1/Items/m1"] = (200, film)
        for layout in [AdaptiveDetailLayout.phone, .pad] {
            let page = try await open(film, layout, until: ["Play"])
            XCTAssertTrue(labels(page).contains("Mark as Unwatched"), "\(layout): \(labels(page))")
        }
    }

    /// #943: at the largest text size there is, nothing runs off the page.
    func testTheLargestTextStaysOnThePage() async throws {
        for layout in [AdaptiveDetailLayout.phone, .pad] {
            let item = try item(#"{"Id":"e3","Name":"Part 3","Type":"Episode","SeriesId":"s1","SeriesName":"Harbour","IndexNumber":3,"ParentIndexNumber":1,"RunTimeTicks":12000000000,"OfficialRating":"TV-MA","Genres":["Documentary","Adventure"]}"#)
            let width: CGFloat = layout == .phone ? 402 : 1024
            var heights: [CGFloat] = []
            for size in [DynamicTypeSize.accessibility1, .accessibility5] {
                let page = NavigationStack {
                    if layout == .phone { PhoneDetailView(item: item) } else { MobileDetailView(item: item) }
                }
                let read = try await read(
                    page.environment(\.dynamicTypeSize, size), width: width, until: ["TMDB", "Dolby"], heading: "Season 1, Episode 3, Part 3"
                )
                let title = try XCTUnwrap(read.first { $0.accessibilityLabel == "Season 1, Episode 3, Part 3" })
                heights.append(title.accessibilityFrame.height)
                // Not the rows of cards, which scroll sideways.
                for element in read {
                    guard let label = element.accessibilityLabel, ["Season 1, Episode 3", "Play", "Resume", "TMDB", "Rotten", "Dolby", "Ends at"]
                        .contains(where: label.hasPrefix) else { continue }
                    let frame = element.accessibilityFrame
                    XCTAssertTrue(frame.minX >= -0.5 && frame.maxX <= width + 0.5, "\(layout), \(size): \(label) at \(frame)")
                }
            }
            XCTAssertGreaterThan(heights[1], heights[0] + 10, "\(layout)")
        }
    }

    /// Plex has no person pages.
    func testACastMemberWithoutAPageOffersNothing() async throws {
        let person = try JSONDecoder().decode(PersonInfo.self, from: Data(#"{"Id":"p1","Name":"Ada Quill","Role":"Keeper"}"#.utf8))
        for opensPerson in [true, false] {
            let page = try await read(MobileCastCard(person: person, opensPerson: opensPerson) {}, width: 402, until: ["Ada"])
            let card = try XCTUnwrap(page.first { $0.accessibilityLabel == "Ada Quill, Keeper" })
            XCTAssertEqual(card.accessibilityTraits.contains(.button), opensPerson)
            XCTAssertEqual(card.accessibilityHint?.isEmpty ?? true, !opensPerson, card.accessibilityHint ?? "")
        }
    }

    /// The badges and season buttons kept their size at every text size.
    func testBadgesGrowWithTheTextSize() {
        func height(_ view: some View, _ size: DynamicTypeSize) -> CGFloat {
            UIHostingController(rootView: view.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: 400, height: 400)).height
        }
        let badges: [(String, AnyView)] = [
            ("4K", AnyView(QualityBadge(label: "4K"))), ("rating", AnyView(ReviewRatingBadge(rating: 8))),
            ("status", AnyView(SeriesStatusBadge(status: .ended)))
        ]
        for (name, badge) in badges {
            XCTAssertGreaterThan(height(badge, .accessibility1), height(badge, .large) + 2, name)
        }
    }
}
