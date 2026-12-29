import CoreSpotlight
import XCTest
@testable import SashimiMobile

/// Answers per host and path; `slowHosts` answer after a delay so the order in
/// which servers reply can differ from saved order.
private final class HardeningStub: URLProtocol {
    @Locked static var routes: [String: String] = [:]     // "host path" -> JSON
    @Locked static var slowHosts: Set<String> = []
    private static let lock = NSLock()

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".hardening.stub") == true
    }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url ?? URL(fileURLWithPath: "/")
        let host = url.host ?? ""
        let (body, slow) = Self.lock.withLock { (Self.routes["\(host) \(url.path)"], Self.slowHosts.contains(host)) }
        let send = { [self] in
            let status = body == nil ? 404 : 200
            if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil) {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
            client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        if slow {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.4, execute: send)
        } else {
            send()
        }
    }

    override func stopLoading() {}
}

/// #409 / #411 hardening: what Spotlight holds, search order, and exact-item playback.
@MainActor
final class SashimiSpotlightHardeningTests: XCTestCase {
    override func setUp() {
        super.setUp()
        HardeningStub.routes = [:]
        HardeningStub.slowHosts = []
        JellyfinClient.testURLProtocolClasses = [HardeningStub.self]
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        super.tearDown()
    }

    // MARK: helpers

    nonisolated private func item(_ id: String, name: String, type: ItemType, seriesId: String? = nil) -> BaseItemDto {
        BaseItemDto(
            id: id, name: name, type: type,
            seriesName: nil, seriesId: seriesId, seasonId: nil, parentId: nil,
            indexNumber: nil, parentIndexNumber: nil, overview: nil,
            runTimeTicks: nil, userData: nil, imageTags: nil,
            backdropImageTags: nil, parentBackdropImageTags: nil,
            primaryImageAspectRatio: nil, mediaType: nil, libraryName: nil,
            productionYear: 2026, communityRating: nil, officialRating: nil,
            genres: nil, taglines: nil, people: nil, criticRating: nil,
            premiereDate: nil, chapters: nil, path: nil, remoteTrailers: nil,
            localTrailerCount: nil, mediaStreams: nil
        )
    }

    nonisolated private func entity(_ itemID: String, server: String = "s1") -> SashimiMediaEntity {
        SashimiMediaEntity(item: item(itemID, name: itemID, type: .movie), serverID: server, serverName: server)
    }

    private func result(_ itemID: String, name: String, server: String) throws -> ServerMediaResult {
        ServerMediaResult(item: item(itemID, name: name, type: .movie), serverID: server, serverName: server,
                          serverURL: try XCTUnwrap(URL(string: "http://\(server).hardening.stub")))
    }

    private func itemJSON(_ id: String, name: String, type: String, seriesId: String? = nil) -> String {
        let series = seriesId.map { #","SeriesId":"\#($0)""# } ?? ""
        return #"{"Id":"\#(id)","Name":"\#(name)","Type":"\#(type)"\#(series)}"#
    }

    // MARK: A + F: what a refresh does to the index

    func testSignedOutClearsTheIndexEvenWithOtherServersSaved() {
        // Sign-out removed the active server, and that server change re-indexed the rest.
        let fetch = SashimiSpotlightServerFetch(entities: [entity("a")], succeeded: true)
        XCTAssertEqual(SashimiSpotlightRefreshPlan.make(isAuthenticated: false, fetches: [fetch]), .clear)
        XCTAssertEqual(SashimiSpotlightRefreshPlan.make(isAuthenticated: true, fetches: []), .clear)
    }

    func testAnOutageKeepsTheIndexInsteadOfEmptyingIt() {
        let down = SashimiSpotlightServerFetch(entities: [], succeeded: false)
        XCTAssertEqual(SashimiSpotlightRefreshPlan.make(isAuthenticated: true, fetches: [down, down]), .keep)
    }

    func testOneServerDownKeepsItsEntriesAndAddsTheOthers() {
        let up = SashimiSpotlightServerFetch(entities: [entity("a"), entity("a"), entity("b")], succeeded: true)
        let down = SashimiSpotlightServerFetch(entities: [], succeeded: false)
        XCTAssertEqual(SashimiSpotlightRefreshPlan.make(isAuthenticated: true, fetches: [up, down]),
                       .upsert([entity("a"), entity("b")]))
        XCTAssertEqual(SashimiSpotlightRefreshPlan.make(isAuthenticated: true, fetches: [up]),
                       .replace([entity("a"), entity("b")]))
    }

    // MARK: G: re-index removes what is gone, keeps what is unreachable

    func testReindexPlanDropsDeletedAndRemovedButNotUnreachable() async throws {
        let ok = SashimiMediaEntityIdentifier(serverID: "s1", itemID: "ok")
        let deleted = SashimiMediaEntityIdentifier(serverID: "s1", itemID: "deleted")
        let removedServer = SashimiMediaEntityIdentifier(serverID: "gone", itemID: "x")
        let offline = SashimiMediaEntityIdentifier(serverID: "s2", itemID: "y")
        let query = SashimiMediaEntityQuery { id in
            switch id {
            case deleted: throw SashimiMediaEntityQueryError.itemDeleted
            case removedServer: return nil
            case offline: throw SashimiMediaEntityQueryError.itemUnavailable
            default: return self.entity(id.itemID, server: id.serverID)
            }
        }

        let plan = try await query.reindexPlan(for: [
            ok.rawValue, deleted.rawValue, removedServer.rawValue, offline.rawValue, "not-an-id"
        ])

        XCTAssertEqual(plan.entities, [entity("ok")])
        XCTAssertEqual(plan.staleIDs, [deleted.rawValue, removedServer.rawValue, "not-an-id"])
    }

    func testDeletedItemsAreStillSkippedByEntityLookups() async throws {
        let deleted = SashimiMediaEntityIdentifier(serverID: "s1", itemID: "deleted")
        let ok = SashimiMediaEntityIdentifier(serverID: "s1", itemID: "ok")
        let query = SashimiMediaEntityQuery { id in
            if id == deleted { throw SashimiMediaEntityQueryError.itemDeleted }
            return self.entity(id.itemID)
        }
        let found = try await query.entities(for: [deleted.rawValue, ok.rawValue])
        XCTAssertEqual(found, [entity("ok")])
    }

    // MARK: C + D: search cards

    func testSearchResultsComeBackInSavedServerOrderNotArrivalOrder() async throws {
        let first = ServerConfig(id: "a", name: "a", url: try XCTUnwrap(URL(string: "http://a.hardening.stub")),
                                 username: "t", userId: "ua", kind: .jellyfin, plex: nil)
        let second = ServerConfig(id: "b", name: "b", url: try XCTUnwrap(URL(string: "http://b.hardening.stub")),
                                  username: "t", userId: "ub", kind: .jellyfin, plex: nil)
        HardeningStub.routes["a.hardening.stub /Users/ua/Items"] =
            #"{"Items":[\#(itemJSON("ma", name: "Dune", type: "Movie"))],"TotalRecordCount":1}"#
        HardeningStub.routes["b.hardening.stub /Users/ub/Items"] =
            #"{"Items":[\#(itemJSON("mb", name: "Dune", type: "Movie"))],"TotalRecordCount":1}"#
        HardeningStub.slowHosts = ["a.hardening.stub"]     // a answers last

        let search = await MultiServerSearchService.searchWithStatus(
            query: "dune", servers: [first, second], tokenProvider: { _ in "t" }
        )

        XCTAssertEqual(search.results.map(\.serverID), ["a", "b"])
    }

    func testOneCardPerTitleWithThePreferredServersCopy() throws {
        let results = [try result("m1", name: "Dune", server: "s1"), try result("m2", name: "Dune", server: "s2"),
                       try result("m3", name: "Arrival", server: "s1")]
        let cards = SashimiSearchCards.entities(from: results, preferredServerID: "s2")
        XCTAssertEqual(cards.map(\.title), ["Dune", "Arrival"])
        XCTAssertEqual(cards.first?.serverID, "s2")
        XCTAssertEqual(SashimiSearchCards.entities(from: results, preferredServerID: nil, limit: 1).count, 1)
    }

    func testNoResultsBecauseServersFailedIsUnreachableNotNoTitles() throws {
        let failed = MultiServerSearchService.SearchResult(results: [], failedServerCount: 1)
        XCTAssertThrowsError(try SashimiSearchCards.checkReachable(failed))
        let empty = MultiServerSearchService.SearchResult(results: [], failedServerCount: 0)
        XCTAssertNoThrow(try SashimiSearchCards.checkReachable(empty))
        let partial = MultiServerSearchService.SearchResult(results: [try result("m", name: "Dune", server: "s1")],
                                                            failedServerCount: 1)
        XCTAssertNoThrow(try SashimiSearchCards.checkReachable(partial))
    }

    // MARK: B: Up Next / Newest start from the picked item

    func testUpNextFromAPickedEpisodeUsesItsSeriesNotItsTitle() async throws {
        let host = "s.hardening.stub"
        HardeningStub.routes["\(host) /Users/u1/Items/ep1"] = itemJSON("ep1", name: "Pilot", type: "Episode", seriesId: "show1")
        HardeningStub.routes["\(host) /Users/u1/Items/show1"] = itemJSON("show1", name: "Ghosts", type: "Series")
        HardeningStub.routes["\(host) /Shows/NextUp"] =
            #"{"Items":[\#(itemJSON("ep2", name: "Second", type: "Episode", seriesId: "show1"))],"TotalRecordCount":1}"#
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://\(host)")), accessToken: "t", userId: "u1")

        let targets = try await SashimiMediaPlaybackResolver.exactTargets(
            client: client, serverID: "s1", serverName: "Home", itemID: "ep1", selection: .upNext
        )

        XCTAssertEqual(targets.map(\.itemID), ["ep2"])
        XCTAssertEqual(targets.first?.serverID, "s1")
    }

    func testAMovieHasNoUpNext() async throws {
        let host = "s.hardening.stub"
        HardeningStub.routes["\(host) /Users/u1/Items/m1"] = itemJSON("m1", name: "Dune", type: "Movie")
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://\(host)")), accessToken: "t", userId: "u1")
        let targets = try await SashimiMediaPlaybackResolver.exactTargets(
            client: client, serverID: "s1", serverName: "Home", itemID: "m1", selection: .upNext
        )
        XCTAssertEqual(targets, [])
    }

    // MARK: sign-out and Spotlight taps

    @MainActor
    func testSignOutDiscardsAWaitingSiriRequest() {
        let coordinator = SashimiIntentCoordinator()
        coordinator.requestOpen(entity: entity("m1"))
        coordinator.discardPendingRoute()
        XCTAssertNil(coordinator.route)
        XCTAssertNil(SashimiIntentCoordinator().route, "nothing persisted to replay after the next sign-in")
    }

    func testSpotlightActivityReadsOnlyEntityIdentifiers() {
        let id = SashimiMediaEntityIdentifier(serverID: "s1", itemID: "m1").rawValue
        XCTAssertEqual(SashimiSpotlightActivity.entityID(from: [CSSearchableItemActivityIdentifier: id]), id)
        XCTAssertNil(SashimiSpotlightActivity.entityID(from: [CSSearchableItemActivityIdentifier: "garbage"]))
        XCTAssertNil(SashimiSpotlightActivity.entityID(from: nil))
    }
}
