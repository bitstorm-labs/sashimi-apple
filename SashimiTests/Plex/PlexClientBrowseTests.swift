import XCTest
@testable import Sashimi

/// `PlexClient`'s browse surface against recorded, scrubbed Plex fixtures.
@MainActor
final class PlexClientBrowseTests: XCTestCase {
    private let suite = "PlexClientBrowseTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard
    private let base = "https://plex.example:32400"
    private let token = "server-token"

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
    }

    override func tearDown() {
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func makeClient(randomIndex: @escaping @Sendable (Int) -> Int = { _ in 0 }) throws -> PlexClient {
        PlexClient(
            serverID: "server-1", baseURL: try XCTUnwrap(URL(string: base)), token: token,
            accountUUID: "account-uuid", machineIdentifier: "machine-1", defaults: defaults,
            randomIndex: randomIndex
        )
    }

    private func route(_ key: String, fixture: String) throws {
        JellyfinRouteStub.routes[key] = (200, try XCTUnwrap(String(bytes: PlexFixture.load(fixture), encoding: .utf8)))
    }

    /// `children-episodes` with per-index field overrides, served at `key`.
    private func routeEpisodes(_ key: String, edit: ([[String: Any]]) -> [[String: Any]]) throws {
        var episodes = try XCTUnwrap(JSONSerialization.jsonObject(with: PlexFixture.load("children-episodes")) as? [String: Any])
        var container = try XCTUnwrap(episodes["MediaContainer"] as? [String: Any])
        container["Metadata"] = edit(try XCTUnwrap(container["Metadata"] as? [[String: Any]]))
        episodes["MediaContainer"] = container
        let body = try XCTUnwrap(String(bytes: JSONSerialization.data(withJSONObject: episodes), encoding: .utf8))
        JellyfinRouteStub.routes[key] = (200, body)
    }

    /// The first episode moved into the specials season (season 0).
    private func routeEpisodesWithSpecial(_ key: String) throws {
        try routeEpisodes(key) { metadata in
            var metadata = metadata
            metadata[0]["parentIndex"] = 0
            return metadata
        }
    }

    private func only(_ path: String) throws -> JellyfinRouteStub.Recorded {
        let requests = JellyfinRouteStub.requests("GET", path)
        XCTAssertEqual(requests.count, 1, "expected one GET \(path)")
        return try XCTUnwrap(requests.first)
    }

    // MARK: Libraries and ids

    func testLibraryViewsKeepMoviesAndShowsWithPrefixedIds() async throws {
        try route("GET /library/sections", fixture: "sections")
        let views = try await makeClient().getLibraryViews()
        XCTAssertEqual(views.map(\.id), ["plex-section-1", "plex-section-2", "plex-section-5"])
        XCTAssertEqual(views.map(\.collectionType), ["movies", "tvshows", "tvshows"])
    }

    func testSectionIdsNeverCollideWithRatingKeys() async throws {
        try route("GET /library/sections", fixture: "sections")
        try route("GET /library/sections/1/all", fixture: "section-movies-all")
        try route("GET /library/metadata/1/children", fixture: "children-seasons")
        let client = try makeClient()
        let views = try await client.getLibraryViews()
        XCTAssertEqual(views.first?.id, PlexTranslator.sectionIdPrefix + "1")

        let movies = try await client.getItems(parentId: views[0].id, includeTypes: [.movie])
        XCTAssertEqual(movies.items.first?.type, .movie)
        XCTAssertEqual(try only("/library/sections/1/all").query["type"], "1")

        let seasons = try await client.getItems(parentId: "1")
        XCTAssertEqual(seasons.items.first?.type, .season)
        _ = try only("/library/metadata/1/children")

        // A section id is never fetched as an item.
        do {
            _ = try await client.getItem(itemId: views[0].id)
            XCTFail("a section id must not be read as an item id")
        } catch {
            XCTAssertEqual(error as? PlexError, .unsupported)
        }
        XCTAssertTrue(JellyfinRouteStub.requests("GET", "/library/metadata/plex-section-1").isEmpty)
    }

    func testSortAndPagingTranslate() async throws {
        try route("GET /library/sections/2/all", fixture: "section-movies-all")
        let response = try await makeClient().getItems(
            parentId: "plex-section-2", includeTypes: [.series], sortBy: "DateCreated",
            sortOrder: "Descending", limit: 25, startIndex: 50, isPlayed: false
        )
        let request = try only("/library/sections/2/all")
        XCTAssertEqual(request.query["sort"], "addedAt:desc")
        XCTAssertEqual(request.query["type"], "2")
        XCTAssertEqual(request.query["unwatched"], "1")
        XCTAssertEqual(request.headers["X-Plex-Container-Start"], "50")
        XCTAssertEqual(request.headers["X-Plex-Container-Size"], "25")
        XCTAssertEqual(response.totalRecordCount, 307)
        XCTAssertEqual(response.items.count, 3)
    }

    func testSortNamesMapToPlexSorts() async throws {
        try route("GET /library/sections/1/all", fixture: "section-movies-all")
        let client = try makeClient()
        // "SortBy SortOrder" → Plex sort.
        let cases: KeyValuePairs = [
            "SortName Ascending": "titleSort",
            "PremiereDate Ascending": "originallyAvailableAt",
            "ProductionYear Descending": "originallyAvailableAt:desc",
            "CommunityRating Descending": "audienceRating:desc",
            "Random Ascending": "random",
            "Runtime Ascending": "titleSort"
        ]
        for (input, _) in cases {
            let parts = input.split(separator: " ").map(String.init)
            _ = try await client.getItems(parentId: "plex-section-1", sortBy: parts[0], sortOrder: parts[1])
        }
        let sent = JellyfinRouteStub.requests("GET", "/library/sections/1/all").map { $0.query["sort"] ?? "nil" }
        XCTAssertEqual(sent, cases.map(\.value))
    }

    func testEpisodeQueriesUseAllLeavesInIndexOrder() async throws {
        try route("GET /library/metadata/47781", fixture: "metadata-show")
        try route("GET /library/metadata/47781/allLeaves", fixture: "children-episodes")
        try route("GET /library/metadata/47782/children", fixture: "children-episodes")
        let client = try makeClient()
        // PlayerViewModel+Loading: a series parent asking for episodes.
        let leaves = try await client.getItems(
            parentId: "47781", includeTypes: [.episode], sortBy: "ParentIndexNumber,IndexNumber", limit: 100
        )
        XCTAssertEqual(leaves.items.first?.type, .episode)
        XCTAssertNil(try only("/library/metadata/47781/allLeaves").query["sort"])
        XCTAssertTrue(JellyfinRouteStub.requests("GET", "/library/metadata/47781/children").isEmpty)

        // PlayerViewModel+EpisodeNavigation: a season parent sorted by index.
        _ = try await client.getItems(parentId: "47782", sortBy: "IndexNumber", limit: 100)
        XCTAssertNil(try only("/library/metadata/47782/children").query["sort"])

        // The default SortName on an item's children keeps Plex's index order too.
        try route("GET /library/metadata/47781/children", fixture: "children-seasons")
        _ = try await client.getItems(parentId: "47781")
        XCTAssertNil(try only("/library/metadata/47781/children").query["sort"])
    }

    func testFilterOnlyPlexCannotAnswerThrowsUnsupported() async throws {
        let client = try makeClient()
        for call in [
            { try await client.getItems(parentId: "plex-section-1", isFavorite: true) },
            {
                try await client.getItems(
                    parentId: "plex-section-1", includeTypes: nil, sortBy: "SortName", sortOrder: "Ascending",
                    limit: 10, startIndex: 0, isPlayed: nil, isFavorite: nil, isResumable: true, personId: nil, searchTerm: nil
                )
            },
            {
                try await client.getItems(
                    parentId: "plex-section-1", includeTypes: nil, sortBy: "SortName", sortOrder: "Ascending",
                    limit: 10, startIndex: 0, isPlayed: nil, isFavorite: nil, isResumable: nil, personId: "p", searchTerm: nil
                )
            }
        ] {
            do {
                _ = try await call()
                XCTFail("expected unsupported")
            } catch {
                XCTAssertEqual(error as? PlexError, .unsupported)
            }
        }
        XCTAssertTrue(JellyfinRouteStub.recorded.isEmpty)
    }

    /// A library's own search field: matched by the server over the whole
    /// section, in the grid's sort, a page at a time.
    func testASectionSearchIsPlexsTitleFilter() async throws {
        try route("GET /library/sections/1/all", fixture: "section-movies-all")
        _ = try await makeClient().getItems(
            parentId: "plex-section-1", includeTypes: [.movie], limit: 25, startIndex: 25, searchTerm: "blade"
        )
        let request = try only("/library/sections/1/all")
        XCTAssertEqual(request.query["title"], "blade")
        XCTAssertEqual(request.query["sort"], "titleSort")
        XCTAssertEqual(request.headers["X-Plex-Container-Start"], "25")
    }

    /// In Plex's query language a comma means OR: "I, Robot" sent as it is
    /// asks for titles with "i" or "robot" in them.
    func testACommaInASearchDoesNotMeanOr() async throws {
        try route("GET /library/sections/1/all", fixture: "section-movies-all")
        let client = try makeClient()
        _ = try await client.getItems(parentId: "plex-section-1", searchTerm: "I, Robot")
        let request = try only("/library/sections/1/all")
        XCTAssertTrue(request.url.contains("title=I&title=Robot"), request.url)

        // Nothing to look for must not list the whole section.
        let none = try await client.getItems(parentId: "plex-section-1", searchTerm: ",")
        XCTAssertEqual(none.totalRecordCount, 0)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/library/sections/1/all").count, 1)
    }

    func testAPlusInASearchReachesPlexAsAPlus() async throws {
        try route("GET /library/sections/1/all", fixture: "section-movies-all")
        try route("GET /hubs/search", fixture: "hubs-search")
        let client = try makeClient()
        _ = try await client.getItems(parentId: "plex-section-1", searchTerm: "Romeo + Juliet")
        XCTAssertTrue(try only("/library/sections/1/all").url.contains("title=Romeo%20%2B%20Juliet"))
        _ = try await client.search(query: "a+b", limit: 5)
        XCTAssertTrue(try only("/hubs/search").url.contains("query=a%2Bb"))
    }

    // MARK: Items and children

    func testGetItemAsksForMarkersAndGuids() async throws {
        try route("GET /library/metadata/47783", fixture: "metadata-episode-dv")
        let item = try await makeClient().getItem(itemId: "47783")
        XCTAssertEqual(item.id, "47783")
        XCTAssertEqual(item.type, .episode)
        let query = try only("/library/metadata/47783").query
        XCTAssertEqual(query["includeMarkers"], "1")
        XCTAssertEqual(query["includeGuids"], "1")
        XCTAssertEqual(query["includeExtras"], "1")
    }

    func testSeasonsAndEpisodes() async throws {
        try route("GET /library/metadata/47781/children", fixture: "children-seasons")
        try route("GET /library/metadata/47782/children", fixture: "children-episodes")
        try route("GET /library/metadata/47781/allLeaves", fixture: "children-episodes")
        let client = try makeClient()
        let seasons = try await client.getSeasons(seriesId: "47781")
        XCTAssertEqual(seasons.map(\.id), ["47782"])
        let inSeason = try await client.getEpisodes(seriesId: "47781", seasonId: "47782")
        XCTAssertEqual(inSeason.count, 6)
        let all = try await client.getEpisodes(seriesId: "47781")
        XCTAssertEqual(all.count, 6)
        _ = try only("/library/metadata/47781/allLeaves")
    }

    // MARK: Home rows

    func testOnDeckFeedsNextUp() async throws {
        try route("GET /library/onDeck", fixture: "ondeck")
        let items = try await makeClient().getNextUp(limit: 12)
        XCTAssertEqual(items.map(\.id), ["46326", "43650", "46064"])
        XCTAssertEqual(try only("/library/onDeck").headers["X-Plex-Container-Size"], "12")
    }

    func testNextUpForSeriesIsFirstUnwatchedLeaf() async throws {
        try route("GET /library/metadata/47781/allLeaves", fixture: "children-episodes")
        let items = try await makeClient().getNextUp(seriesId: "47781", limit: 1)
        XCTAssertEqual(items.map(\.id), ["47783"])
        XCTAssertEqual(try only("/library/metadata/47781/allLeaves").query["unwatched"], "1")
    }

    func testNextUpForSeriesSkipsSpecials() async throws {
        try routeEpisodesWithSpecial("GET /library/metadata/47781/allLeaves")
        let items = try await makeClient().getNextUp(seriesId: "47781", limit: 1)
        XCTAssertEqual(items.map(\.id), ["47785"])
        // The whole unwatched list is read, so a run of specials can't hide season 1.
        XCTAssertNil(try only("/library/metadata/47781/allLeaves").headers["X-Plex-Container-Size"])
    }

    func testResumeItemsComeFromContinueWatchingHub() async throws {
        try route("GET /hubs/continueWatching/items", fixture: "hub-continue-watching")
        let items = try await makeClient().getResumeItems()
        // The fixture's three items all carry a viewOffset.
        XCTAssertEqual(items.map(\.id), ["46326", "43650", "40880"])
        XCTAssertEqual(items.first?.userData?.playbackPositionTicks, 600_000 * 10_000)
    }

    func testResumeItemsDropEntriesWithoutViewOffset() async throws {
        try route("GET /hubs/continueWatching/items", fixture: "ondeck")
        let items = try await makeClient().getResumeItems()
        // ondeck's third item (46064) has no viewOffset.
        XCTAssertEqual(items.map(\.id), ["46326", "43650"])
    }

    func testContinueWatchingPluginIsNil() async throws {
        let client = try makeClient()
        let row = try await client.getContinueWatching()
        XCTAssertNil(row)
        let recent = try await client.getRecentlyPlayedEpisodes()
        XCTAssertEqual(recent, [])
        XCTAssertTrue(JellyfinRouteStub.recorded.isEmpty)
    }

    func testLatestMediaUsesRecentlyAdded() async throws {
        try route("GET /library/sections/2/recentlyAdded", fixture: "recently-added")
        try route("GET /library/recentlyAdded", fixture: "recently-added")
        let client = try makeClient()
        let section = try await client.getLatestMedia(parentId: "plex-section-2", limit: 16)
        XCTAssertEqual(section.count, 3)
        let sectionRequest = try only("/library/sections/2/recentlyAdded")
        XCTAssertEqual(sectionRequest.headers["X-Plex-Container-Size"], "16")
        // HomeViewModel's hero relies on the default includeWatched: false.
        XCTAssertEqual(sectionRequest.query["unwatched"], "1")
        let all = try await client.getLatestMedia(parentId: nil, limit: 8, includeWatched: true)
        XCTAssertEqual(all.map(\.id), ["49040", "49037", "48969"])
        XCTAssertNil(try only("/library/recentlyAdded").query["unwatched"])
    }

    // MARK: Random, first episode, ancestors

    func testRandomEpisodeUsesInjectedIndex() async throws {
        try route("GET /library/metadata/47781", fixture: "metadata-show")
        try route("GET /library/metadata/47781/allLeaves", fixture: "children-episodes")
        let picked = try await makeClient(randomIndex: { $0 - 1 }).getRandomItem(parentId: "47781", itemTypes: [.episode])
        XCTAssertEqual(picked?.id, "47789")
    }

    func testFirstRegularEpisodeSkipsSpecials() async throws {
        try routeEpisodesWithSpecial("GET /library/metadata/47781/allLeaves")

        let first = try await makeClient().firstRegularEpisode(seriesId: "47781", unplayedOnly: true)
        XCTAssertEqual(first?.id, "47785")
        XCTAssertEqual(try only("/library/metadata/47781/allLeaves").query["unwatched"], "1")
    }

    func testAncestorsAreTheSeries() async throws {
        try route("GET /library/metadata/47783", fixture: "metadata-episode-dv")
        try route("GET /library/metadata/47781", fixture: "metadata-show")
        let ancestors = try await makeClient().getItemAncestors(itemId: "47783")
        XCTAssertEqual(ancestors.map(\.id), ["47781"])
        XCTAssertEqual(ancestors.first?.type, .series)
    }

    // MARK: Extras and themes

    func testLocalTrailersAreTrailerExtras() async throws {
        try route("GET /library/metadata/47781/extras", fixture: "extras")
        let trailers = try await makeClient().getLocalTrailers(itemId: "47781")
        XCTAssertEqual(trailers.map(\.id), ["47791", "47674", "47675"])
    }

    func testThemeSongFromGrandparentThemeAndTokenisedAudioURL() async throws {
        // ondeck's second item is an episode that inherits its show's theme.
        let ondeck = try XCTUnwrap(JSONSerialization.jsonObject(with: PlexFixture.load("ondeck")) as? [String: Any])
        let deck = try XCTUnwrap(ondeck["MediaContainer"] as? [String: Any])
        let episode = try XCTUnwrap((deck["Metadata"] as? [[String: Any]])?[1])
        let body = try JSONSerialization.data(withJSONObject: ["MediaContainer": ["size": 1, "Metadata": [episode]]])
        JellyfinRouteStub.routes["GET /library/metadata/43650"] = (200, try XCTUnwrap(String(bytes: body, encoding: .utf8)))
        let client = try makeClient()
        let themes = try await client.getThemeSongs(itemId: "43650")
        XCTAssertEqual(themes.map(\.id), ["/library/metadata/17169/theme/1700000000"])

        let audioURL = await client.getAudioStreamURL(itemId: themes[0].id)
        let url = try XCTUnwrap(audioURL)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "plex.example")
        XCTAssertEqual(components.path, "/library/metadata/17169/theme/1700000000")
        XCTAssertEqual(components.queryItems, [URLQueryItem(name: "X-Plex-Token", value: token)])
    }

    func testNoThemeMeansNoThemeSongs() async throws {
        try route("GET /library/metadata/46147", fixture: "section-movies-all")
        let themes = try await makeClient().getThemeSongs(itemId: "46147")
        XCTAssertEqual(themes, [])
    }

    // MARK: Gated writes

    func testGatedWritesNeedNoServerCall() async throws {
        let client = try makeClient()
        try await client.markFavorite(itemId: "1")
        try await client.removeFavorite(itemId: "1")
        let hidden = try await client.hideFromContinueWatching(episodeId: "1")
        XCTAssertFalse(hidden)
        try await client.unhideFromContinueWatching(episodeId: "1")
        XCTAssertTrue(JellyfinRouteStub.recorded.isEmpty)
    }
}

// MARK: - Headers, repoint, errors

extension PlexClientBrowseTests {
    func testTokenTravelsInHeaderNotQuery() async throws {
        try route("GET /library/sections", fixture: "sections")
        try route("GET /library/onDeck", fixture: "ondeck")
        try route("GET /hubs/search", fixture: "hubs-search")
        try route("GET /library/metadata/47783", fixture: "metadata-episode-dv")
        let client = try makeClient()
        _ = try await client.getLibraryViews()
        _ = try await client.getNextUp()
        _ = try await client.search(query: "x")
        _ = try await client.getItem(itemId: "47783")
        XCTAssertEqual(JellyfinRouteStub.recorded.count, 4)
        var wrong: [String] = []
        for request in JellyfinRouteStub.recorded {
            if request.query["X-Plex-Token"] != nil || request.url.contains(token) { wrong.append("\(request.path): token in the URL") }
            if request.headers["X-Plex-Token"] != token { wrong.append("\(request.path): no token header") }
            if request.headers["Accept"] != "application/json" { wrong.append("\(request.path): Accept") }
            if request.headers["X-Plex-Client-Identifier"] != PlexClientIdentity.identifier(defaults: defaults) {
                wrong.append("\(request.path): client identifier")
            }
        }
        XCTAssertEqual(wrong, [])
    }

    func testRepointMovesRequestsAndAudioURLs() async throws {
        try route("GET /library/sections", fixture: "sections")
        let client = try makeClient()
        let moved = try XCTUnwrap(URL(string: "https://192-0-2-20.abc.plex.direct:32400"))
        await client.repoint(baseURL: moved)
        XCTAssertEqual(client.baseURL, moved)
        let serverURL = await client.currentServerURL
        XCTAssertEqual(serverURL, moved)
        _ = try await client.getLibraryViews()
        XCTAssertEqual(JellyfinRouteStub.recorded.first?.host, "192-0-2-20.abc.plex.direct")
        let audio = await client.getAudioStreamURL(itemId: "/library/metadata/1/theme/2")
        XCTAssertEqual(audio?.host, "192-0-2-20.abc.plex.direct")
    }

    func testUnauthorizedNotifiesFailureHandler() async throws {
        JellyfinRouteStub.routes["GET /library/sections"] = (401, "")
        let client = try makeClient()
        let received = FailureLog()
        await client.setOnFailure { await received.append($0) }
        do {
            _ = try await client.getLibraryViews()
            XCTFail("expected unauthorized")
        } catch {
            XCTAssertEqual(error as? PlexError, .unauthorized)
        }
        let failures = await received.items
        XCTAssertEqual(failures, [.unauthorized])
    }

    func testTransportFailureNotifiesNetwork() async throws {
        JellyfinRouteStub.transportFailures = ["GET /library/onDeck"]
        let client = try makeClient()
        let received = FailureLog()
        await client.setOnFailure { await received.append($0) }
        do {
            _ = try await client.getNextUp()
            XCTFail("expected network")
        } catch {
            XCTAssertEqual(error as? PlexError, .network)
        }
        let failures = await received.items
        XCTAssertEqual(failures, [.network])
    }

    func testOtherStatusesDoNotNotify() async throws {
        JellyfinRouteStub.routes["GET /library/onDeck"] = (500, "")
        let client = try makeClient()
        let received = FailureLog()
        await client.setOnFailure { await received.append($0) }
        do {
            _ = try await client.getNextUp()
            XCTFail("expected a status error")
        } catch {
            XCTAssertEqual(error as? PlexError, .httpStatus(500))
        }
        let failures = await received.items
        XCTAssertEqual(failures, [])
    }
}

// MARK: - Search

extension PlexClientBrowseTests {
    func testSearchKeepsMovieAndShowHubsLikeJellyfin() async throws {
        try route("GET /hubs/search", fixture: "hubs-search")
        let results = try await makeClient().search(query: "title", limit: 10)
        // Hub order in the fixture: show (2), movie (2), episode (3). Jellyfin's
        // search asks for Movie,Series only, so episodes and other hubs drop.
        XCTAssertEqual(results.map(\.type), [.series, .series, .movie, .movie])
        let query = try only("/hubs/search").query
        XCTAssertEqual(query["query"], "title")
        XCTAssertEqual(query["limit"], "10")
    }

    func testSearchCapsResultsAtLimit() async throws {
        try route("GET /hubs/search", fixture: "hubs-search")
        // Plex's limit is per hub; the whole list must still stop at 3.
        let results = try await makeClient().search(query: "title", limit: 3)
        XCTAssertEqual(results.map(\.type), [.series, .series, .movie])
    }

    /// A common word ranks the episode hub first and fills it to the limit;
    /// the movie and show hits must still come back.
    func testSearchEpisodeHubFirstStillReturnsMoviesAndShows() async throws {
        var search = try XCTUnwrap(JSONSerialization.jsonObject(with: PlexFixture.load("hubs-search")) as? [String: Any])
        var container = try XCTUnwrap(search["MediaContainer"] as? [String: Any])
        var hubs = try XCTUnwrap(container["Hub"] as? [[String: Any]])
        let episodeHub = try XCTUnwrap(hubs.firstIndex { $0["type"] as? String == "episode" })
        hubs.insert(hubs.remove(at: episodeHub), at: 0)
        container["Hub"] = hubs
        search["MediaContainer"] = container
        JellyfinRouteStub.routes["GET /hubs/search"] = (
            200, try XCTUnwrap(String(bytes: JSONSerialization.data(withJSONObject: search), encoding: .utf8))
        )
        let results = try await makeClient().search(query: "title", limit: 3)
        XCTAssertEqual(results.map(\.type), [.series, .series, .movie])
    }
}

// MARK: - Episodes under a season or a show

extension PlexClientBrowseTests {
    /// Up Next asks a SEASON for its episodes: Plex's `/allLeaves` on a season
    /// returns nothing, so seasons list `/children`; only a show uses `/allLeaves`.
    func testEpisodesOfASeasonUseChildrenAndOfAShowUseAllLeaves() async throws {
        JellyfinRouteStub.routes["GET /library/metadata/47782"] = (200, """
        {"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"47782","type":"season","title":"Season 1","index":1}]}}
        """)
        try route("GET /library/metadata/47781", fixture: "metadata-show")
        try route("GET /library/metadata/47782/children", fixture: "children-episodes")
        try route("GET /library/metadata/47781/allLeaves", fixture: "children-episodes")
        let client = try makeClient()

        let inSeason = try await client.getPlayerItems(
            parentId: "47782", includeTypes: [.episode], sortBy: "IndexNumber", limit: 100
        )
        XCTAssertEqual(inSeason.items.count, 6)
        _ = try only("/library/metadata/47782/children")
        XCTAssertTrue(JellyfinRouteStub.requests("GET", "/library/metadata/47782/allLeaves").isEmpty)

        let inShow = try await client.getItems(
            parentId: "47781", includeTypes: [.episode], sortBy: "ParentIndexNumber,IndexNumber", limit: 1, isPlayed: false
        )
        XCTAssertEqual(inShow.items.first?.type, .episode)
        XCTAssertEqual(try only("/library/metadata/47781/allLeaves").query["unwatched"], "1")
        XCTAssertTrue(JellyfinRouteStub.requests("GET", "/library/metadata/47781/children").isEmpty)

        // A random episode from a season comes from its children too.
        _ = try await client.getRandomItem(parentId: "47782", itemTypes: [.episode])
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/library/metadata/47782/children").count, 2)
        // A parent's type is looked up once.
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/library/metadata/47782").count, 1)
    }
}

// MARK: - Watched-only filter

extension PlexClientBrowseTests {
    // LibraryView's Watched filter sends isPlayed: true. Checked against a real
    // server: `viewCount>>=0` gives exactly the played movies, `viewCount>>=1`
    // only those played more than once; `unwatchedLeaves=0` gives fully
    // watched shows; `/allLeaves` ignores every watched filter.

    func testWatchedFilterForMovieSection() async throws {
        try route("GET /library/sections/1/all", fixture: "section-movies-all")
        _ = try await makeClient().getItems(parentId: "plex-section-1", includeTypes: [.movie], isPlayed: true)
        let request = try only("/library/sections/1/all")
        XCTAssertEqual(request.query["viewCount>>"], "0")
        XCTAssertTrue(request.url.contains("viewCount%3E%3E=0"), "the operator must be percent-encoded")
        XCTAssertNil(request.query["unwatched"])
        XCTAssertNil(request.query["unwatchedLeaves"])
    }

    /// Task 15 carry: LibraryView's own type mapping for a show library
    /// reaches Plex as `type=2`, which the Watched filter needs.
    func testLibraryViewShowLibraryWatchedFilterSendsShowType() async throws {
        try route("GET /library/sections/2/all", fixture: "section-movies-all")
        _ = try await makeClient().getItems(
            parentId: "plex-section-2", includeTypes: LibraryGridLoader.includeTypes(for: "tvshows"), isPlayed: true
        )
        let request = try only("/library/sections/2/all")
        XCTAssertEqual(request.query["type"], "2")
        XCTAssertEqual(request.query["unwatchedLeaves"], "0")
    }

    func testWatchedFilterForShowSection() async throws {
        try route("GET /library/sections/2/all", fixture: "section-movies-all")
        _ = try await makeClient().getItems(parentId: "plex-section-2", includeTypes: [.series], isPlayed: true)
        let request = try only("/library/sections/2/all")
        XCTAssertEqual(request.query["type"], "2")
        XCTAssertEqual(request.query["unwatchedLeaves"], "0")
        XCTAssertNil(request.query["viewCount>>"])
        XCTAssertNil(request.query["unwatched"])
    }

    func testWatchedChildrenAreFilteredAndPagedLocally() async throws {
        try route("GET /library/metadata/47781", fixture: "metadata-show")
        try routeEpisodes("GET /library/metadata/47781/allLeaves") { metadata in
            var metadata = metadata
            for index in [1, 3, 5] { metadata[index]["viewCount"] = 1 }
            return metadata
        }
        let response = try await makeClient().getItems(
            parentId: "47781", includeTypes: [.episode], sortBy: "ParentIndexNumber,IndexNumber",
            limit: 2, startIndex: 1, isPlayed: true
        )
        XCTAssertEqual(response.items.map(\.id), ["47787", "47789"])
        XCTAssertEqual(response.totalRecordCount, 3)
        let request = try only("/library/metadata/47781/allLeaves")
        XCTAssertNil(request.query["unwatched"])
        XCTAssertNil(request.headers["X-Plex-Container-Start"])
        XCTAssertNil(request.headers["X-Plex-Container-Size"])
    }
}

private actor FailureLog {
    private(set) var items: [PlexClientFailure] = []
    func append(_ failure: PlexClientFailure) { items.append(failure) }
}
