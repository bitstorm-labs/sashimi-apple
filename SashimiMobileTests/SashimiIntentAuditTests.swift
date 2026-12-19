import Foundation
import XCTest
@testable import SashimiMobile

/// Answers for `*.intents.stub` only. A host (or "host path") in `downHosts`
/// refuses the connection, as a server that is switched off does.
final class IntentAuditStub: URLProtocol {
    nonisolated(unsafe) static var routes: [String: String] = [:]     // "host path" -> JSON
    nonisolated(unsafe) static var downHosts: Set<String> = []
    nonisolated(unsafe) static var asked: [String] = []               // "host path"
    private static let lock = NSLock()

    static func reset() { lock.withLock { routes = [:]; downHosts = []; asked = [] } }
    static func requests() -> [String] { lock.withLock { asked } }

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".intents.stub") == true
    }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url ?? URL(fileURLWithPath: "/")
        let host = url.host ?? ""
        let (body, down) = Self.lock.withLock {
            Self.asked.append("\(host) \(url.path)")
            let key = "\(host) \(url.path)"
            return (Self.routes[key], Self.downHosts.contains(host) || Self.downHosts.contains(key))
        }
        if down {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        if let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1",
                                          headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// #997: the Siri / Shortcuts audit findings.
final class SashimiIntentAuditTests: XCTestCase {
    override func setUp() {
        super.setUp()
        IntentAuditStub.reset()
        JellyfinClient.testURLProtocolClasses = [IntentAuditStub.self]
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        IntentAuditStub.reset()
        super.tearDown()
    }

    private func episode(_ id: String, season: Int, number: Int, premiered: String) throws -> BaseItemDto {
        let json = #"""
        {"Id":"\#(id)","Name":"\#(id)","Type":"Episode","SeriesId":"show","SeriesName":"Ghosts",
         "ParentIndexNumber":\#(season),"IndexNumber":\#(number),"PremiereDate":"\#(premiered)"}
        """#
        return try JSONDecoder().decode(BaseItemDto.self, from: Data(json.utf8))
    }

    private func itemJSON(_ id: String, name: String, type: String, seriesId: String? = nil) -> String {
        let series = seriesId.map { #","SeriesId":"\#($0)""# } ?? ""
        return #"{"Id":"\#(id)","Name":"\#(name)","Type":"\#(type)"\#(series)}"#
    }

    // MARK: newest episode dates

    /// Jellyfin sends PremiereDate with seven fractional digits. The default
    /// ISO 8601 formatter can't read them, so "newest" fell back to season and
    /// episode numbers and picked S2E5 over a special that aired later.
    func testNewestEpisodeReadsJellyfinsFractionalPremiereDates() throws {
        let episodes = [
            try episode("s2e5", season: 2, number: 5, premiered: "2026-01-01T00:00:00.0000000Z"),
            try episode("special", season: 0, number: 1, premiered: "2026-03-01T20:00:00.0000000Z"),
            try episode("s2e4", season: 2, number: 4, premiered: "2025-12-25T00:00:00.1234567Z")
        ]
        XCTAssertEqual(SashimiMediaPlaybackResolver.newestEpisode(from: episodes)?.id, "special")
    }

    func testNewestEpisodeStillReadsDatesWithoutFractions() throws {
        let episodes = [
            try episode("later", season: 1, number: 1, premiered: "2026-02-01T00:00:00Z"),
            try episode("earlier", season: 1, number: 2, premiered: "2026-01-01T00:00:00Z")
        ]
        XCTAssertEqual(SashimiMediaPlaybackResolver.newestEpisode(from: episodes)?.id, "later")
    }

    // MARK: failures are not "not found"

    /// The show answered, then its Up Next request failed: that is a server
    /// that stopped answering, not a show with nothing up next.
    func testUpNextOnAServerThatStopsAnsweringIsAFailureNotAnEmptyAnswer() async throws {
        let host = "flaky.intents.stub"
        IntentAuditStub.routes["\(host) /Users/u1/Items/ep1"] = itemJSON("ep1", name: "Pilot", type: "Episode",
                                                                          seriesId: "show1")
        IntentAuditStub.routes["\(host) /Users/u1/Items/show1"] = itemJSON("show1", name: "Ghosts", type: "Series")
        IntentAuditStub.downHosts = ["\(host) /Shows/NextUp"]
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://\(host)")), accessToken: "t",
                                    userId: "u1")

        do {
            _ = try await SashimiMediaPlaybackResolver.exactTargets(
                client: client, serverID: "s1", serverName: "Home", itemID: "ep1", selection: .upNext
            )
            XCTFail("an unreachable server must not read as an empty Up Next")
        } catch {}
    }

    // MARK: pending routes

    /// A play request left behind by a killed app replayed on any launch in
    /// the next ten minutes. A cold launch and session restore take seconds.
    @MainActor
    func testAPendingRouteOlderThanTwoMinutesIsNotReplayed() throws {
        let entity = SashimiMediaEntity(id: "s:i", title: "Ghosts", serverID: "s", serverName: "Home", itemID: "i",
                                        mediaType: "Episode", year: nil)
        let route = SashimiIntentCoordinator.Route.play(.init(id: UUID(), entity: entity))
        let saved = Date(timeIntervalSince1970: 1_000_000)
        let data = try XCTUnwrap(SashimiIntentCoordinator.encodePersisted(route, at: saved))

        XCTAssertEqual(SashimiIntentCoordinator.decodePersisted(data, now: saved.addingTimeInterval(60)), route)
        XCTAssertNil(SashimiIntentCoordinator.decodePersisted(data, now: saved.addingTimeInterval(3 * 60)))
    }

    // MARK: entities(for:)

    /// One saved server with no token used to fail the whole batch, so Siri
    /// lost the titles on every healthy server too.
    func testOneServerMissingItsTokenKeepsTheOtherServersEntities() async throws {
        let healthy = SashimiMediaEntityIdentifier(serverID: "s1", itemID: "m1")
        let signedOut = SashimiMediaEntityIdentifier(serverID: "s2", itemID: "m2")
        let query = SashimiMediaEntityQuery { identifier in
            if identifier.serverID == "s2" { throw SashimiMediaEntityQueryError.authenticationRequired }
            return SashimiMediaEntity(id: identifier.rawValue, title: "Dune", serverID: identifier.serverID,
                                      serverName: "Home", itemID: identifier.itemID, mediaType: "Movie", year: nil)
        }

        let found = try await query.entities(for: [signedOut.rawValue, healthy.rawValue])

        XCTAssertEqual(found.map(\.id), [healthy.rawValue])
    }

    /// When nothing resolves because the only server needs a sign-in, Siri
    /// still says so rather than "not found".
    func testOnlyServerMissingItsTokenStillAsksForSignIn() async {
        let signedOut = SashimiMediaEntityIdentifier(serverID: "s2", itemID: "m2")
        let query = SashimiMediaEntityQuery { _ in throw SashimiMediaEntityQueryError.authenticationRequired }
        do {
            _ = try await query.entities(for: [signedOut.rawValue])
            XCTFail("expected a sign-in error")
        } catch let error as SashimiMediaEntityQueryError {
            XCTAssertEqual(error, .authenticationRequired)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    // MARK: phrase parsing

    /// A title that contains a directive word is a title, not a directive:
    /// only the start or end of the phrase can ask for Resume or Up Next.
    func testDirectiveWordsInsideATitleAreNotDirectives() {
        let cases: [(String, String)] = [
            ("Play The Resume Game in Sashimi", "The Resume Game"),
            ("Play The Next Episode in Sashimi", "The Next Episode"),
            ("Watch Waiting for the Next Episode Club", "Waiting for the Next Episode Club"),
            ("Play Pick Up the Pieces", "Pick Up the Pieces")
        ]
        for (phrase, title) in cases {
            let request = SashimiPlaybackRequest(rawTerm: phrase)
            XCTAssertEqual(request.selection, .automatic, phrase)
            XCTAssertEqual(request.title, title, phrase)
        }
    }

    func testDirectivesAtThePhraseEdgesStillWork() {
        let cases: [String: (title: String, selection: SashimiPlaybackSelection)] = [
            "Resume Ghosts in Sashimi": ("Ghosts", .resume),
            "Continue watching The Resume Game": ("The Resume Game", .resume),
            "Ghosts next episode": ("Ghosts", .upNext),
            "Ghosts up next in Sashimi": ("Ghosts", .upNext),
            "Play the next episode of The Next Episode": ("The Next Episode", .upNext),
            "Play the newest episode of Ghosts": ("Ghosts", .newestEpisode),
            "Ghosts latest episode": ("Ghosts", .newestEpisode)
        ]
        for (phrase, (title, selection)) in cases {
            let request = SashimiPlaybackRequest(rawTerm: phrase)
            XCTAssertEqual(request.selection, selection, phrase)
            XCTAssertEqual(request.title, title, phrase)
            XCTAssertTrue(request.hasExplicitPlaybackDirective, phrase)
        }
    }
}
