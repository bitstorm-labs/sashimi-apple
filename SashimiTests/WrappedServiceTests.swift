import XCTest
@testable import Sashimi

/// Canned `GET /SashimiLists/Wrapped` bodies, shared with the Wrapped view and
/// view-model tests.
enum WrappedFixtures {
    static let fullJSON = """
    {"year":2026,"window":{"opens":"2026-12-01","closes":"2027-01-07","open":true},"preview":false,
    "eligible":true,"since":"2026-01-26","totalSeconds":2840400,"episodes":2237,"movies":20,
    "showOfYear":{"id":"s1","name":"Doctor Who","seconds":252000,"episodes":214},
    "topShows":[{"id":"s1","name":"Doctor Who","seconds":252000},
    {"id":"s2","name":"Bluey","seconds":180000},
    {"id":null,"name":"Taskmaster","seconds":120000},
    {"id":"s4","name":"Star Trek","seconds":90000},
    {"id":"s5","name":"Bewitched","seconds":60000}],
    "movieOfYear":{"id":null,"name":"The King's Speech","plays":11},
    "topGenre":"Drama","viewerType":"night_owl","peakHour":22,
    "biggestDay":{"date":"2026-08-09","seconds":25200},"longestStreakDays":23}
    """

    static let closedJSON = """
    {"year":2026,"window":{"opens":"2026-12-01","closes":"2027-01-07","open":false},"preview":false,
    "eligible":false,"since":null,"totalSeconds":0,"episodes":0,"movies":0,"showOfYear":null,
    "topShows":[],"movieOfYear":null,"topGenre":null,"viewerType":null,"peakHour":null,
    "biggestDay":null,"longestStreakDays":0}
    """

    /// The owner's year from a server that also lists earlier years.
    static let withPastYearsJSON = fullJSON.replacingOccurrences(
        of: #""longestStreakDays":23}"#, with: #""longestStreakDays":23,"pastYears":[2025,2024]}"#)

    /// An earlier year, fetched with `year=2025` during the current season.
    static let pastYearJSON = """
    {"year":2025,"window":{"opens":"2026-12-01","closes":"2027-01-07","open":true},"preview":false,
    "eligible":true,"since":"2025-02-11","totalSeconds":1440000,"episodes":812,"movies":31,
    "showOfYear":{"id":"s9","name":"Bluey","seconds":180000,"episodes":150},
    "topShows":[{"id":"s9","name":"Bluey","seconds":180000},{"id":"s1","name":"Doctor Who","seconds":90000}],
    "movieOfYear":null,"topGenre":"Animation","viewerType":"daytime","peakHour":15,
    "biggestDay":null,"longestStreakDays":5,"pastYears":[]}
    """

    /// A movie-only viewer: stats, but no show of the year.
    static let noShowsJSON = """
    {"year":2026,"window":{"opens":"2026-12-01","closes":"2027-01-07","open":true},"preview":false,
    "eligible":true,"since":"2026-03-02","totalSeconds":72000,"episodes":0,"movies":9,
    "showOfYear":null,"topShows":[],"movieOfYear":{"id":"m1","name":"Heat","plays":2},
    "topGenre":"Crime","viewerType":"prime_time","peakHour":20,
    "biggestDay":{"date":"2026-05-01","seconds":14400},"longestStreakDays":3}
    """
}

/// The Wrapped model and the client call behind it, against a stubbed server.
@MainActor
final class WrappedServiceTests: XCTestCase {
    private let path = "/SashimiLists/Wrapped"

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        super.tearDown()
    }

    private func service() throws -> WrappedService {
        let url = try XCTUnwrap(URL(string: "http://stub.local"))
        return WrappedService(client: JellyfinClient(serverURL: url, accessToken: "token", userId: "me"))
    }

    private func decode(_ json: String) throws -> Wrapped {
        try JSONDecoder().decode(Wrapped.self, from: Data(json.utf8))
    }

    func testDecodesTheOwnersYear() throws {
        let wrapped = try decode(WrappedFixtures.fullJSON)
        XCTAssertEqual(wrapped.year, 2026)
        XCTAssertEqual(wrapped.window, WrappedWindow(opens: "2026-12-01", closes: "2027-01-07", open: true))
        XCTAssertFalse(wrapped.preview)
        XCTAssertTrue(wrapped.eligible)
        XCTAssertEqual(wrapped.since, "2026-01-26")
        XCTAssertEqual(wrapped.totalSeconds, 2_840_400)
        XCTAssertEqual(wrapped.episodes, 2237)
        XCTAssertEqual(wrapped.movies, 20)
        XCTAssertEqual(wrapped.showOfYear, WrappedShowOfYear(id: "s1", name: "Doctor Who", seconds: 252_000, episodes: 214))
        XCTAssertEqual(wrapped.topShows.count, 5)
        XCTAssertEqual(wrapped.topShows.first?.name, "Doctor Who")
        XCTAssertNil(wrapped.topShows[2].id)
        XCTAssertEqual(wrapped.movieOfYear, WrappedMovieOfYear(id: nil, name: "The King's Speech", plays: 11))
        XCTAssertEqual(wrapped.topGenre, "Drama")
        XCTAssertEqual(wrapped.viewerType, "night_owl")
        XCTAssertEqual(wrapped.viewer, .nightOwl)
        XCTAssertEqual(wrapped.peakHour, 22)
        XCTAssertEqual(wrapped.biggestDay, WrappedDay(date: "2026-08-09", seconds: 25_200))
        XCTAssertEqual(wrapped.longestStreakDays, 23)
    }

    func testDecodesAClosedWindowWithNoStats() throws {
        let wrapped = try decode(WrappedFixtures.closedJSON)
        XCTAssertFalse(wrapped.window.open)
        XCTAssertFalse(wrapped.eligible)
        XCTAssertNil(wrapped.showOfYear)
        XCTAssertEqual(wrapped.topShows, [])
        XCTAssertNil(wrapped.viewer)
        XCTAssertNil(wrapped.biggestDay)
    }

    func testDecodesAMovieOnlyViewer() throws {
        let wrapped = try decode(WrappedFixtures.noShowsJSON)
        XCTAssertNil(wrapped.showOfYear)
        XCTAssertEqual(wrapped.movieOfYear?.id, "m1")
        XCTAssertEqual(wrapped.viewer, .primeTime)
    }

    func testAMissingKeyDoesNotMakeTheFeatureVanish() throws {
        let wrapped = try decode("""
        {"year":2026,"window":{"opens":"2026-12-01","closes":"2027-01-07","open":true},"preview":false,"eligible":true}
        """)
        XCTAssertEqual(wrapped.topShows, [])
        XCTAssertEqual(wrapped.totalSeconds, 0)
        XCTAssertEqual(wrapped.longestStreakDays, 0)
    }

    func testDecodesPastYearsNewestFirst() throws {
        XCTAssertEqual(try decode(WrappedFixtures.withPastYearsJSON).pastYears, [2025, 2024])
    }

    /// Servers before Sashimi Lists 0.5.0.0 don't send `pastYears`.
    func testAServerWithoutPastYearsMeansNone() throws {
        XCTAssertEqual(try decode(WrappedFixtures.fullJSON).pastYears, [])
    }

    func testLoadingAYearSendsIt() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.pastYearJSON)
        let loaded = try await service().load(timeZone: "America/Denver", year: 2025)
        XCTAssertEqual(loaded?.year, 2025)
        let sent = try XCTUnwrap(JellyfinRouteStub.requests("GET", path).last)
        XCTAssertEqual(sent.query, ["tz": "America/Denver", "year": "2025"])
    }

    func testUnknownViewerTypeHasNoLabel() throws {
        let wrapped = try decode(WrappedFixtures.fullJSON.replacingOccurrences(of: "night_owl", with: "vampire"))
        XCTAssertEqual(wrapped.viewerType, "vampire")
        XCTAssertNil(wrapped.viewer)
    }

    func testViewerTypeLabels() {
        XCTAssertEqual(WrappedViewerType.earlyBird.label, "Early bird")
        XCTAssertEqual(WrappedViewerType.daytime.label, "Daytime viewer")
        XCTAssertEqual(WrappedViewerType.primeTime.label, "Prime-time viewer")
        XCTAssertEqual(WrappedViewerType.nightOwl.label, "Night owl")
    }

    func testLoadSendsTheTimeZoneAndNoYear() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.fullJSON)
        let loaded = try await service().load(timeZone: "America/Denver")
        XCTAssertEqual(loaded?.year, 2026)
        let sent = try XCTUnwrap(JellyfinRouteStub.requests("GET", path).last)
        XCTAssertEqual(sent.query, ["tz": "America/Denver"])
    }

    func testAPlusInTheTimeZoneReachesTheServerEncoded() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.fullJSON)
        _ = try await service().load(timeZone: "Etc/GMT+7")
        let url = try XCTUnwrap(JellyfinRouteStub.requests("GET", path).last?.url)
        XCTAssertTrue(url.contains("tz=Etc/GMT%2B7"), url)
        XCTAssertFalse(url.contains("GMT+7"), url)
    }

    func testALongTimeZoneGoesThroughIntact() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.fullJSON)
        _ = try await service().load(timeZone: "America/Argentina/Buenos_Aires")
        let sent = try XCTUnwrap(JellyfinRouteStub.requests("GET", path).last)
        XCTAssertTrue(sent.url.contains("tz=America/Argentina/Buenos_Aires"), sent.url)
        XCTAssertEqual(sent.query["tz"], "America/Argentina/Buenos_Aires")
    }

    func testLoadReturnsNilWhenTheServerHasNoWrappedRoute() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (404, "")
        let loaded = try await service().load(timeZone: "America/Denver")
        XCTAssertNil(loaded)
    }

    func testLoadStillThrowsOnOtherFailures() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (500, "")
        do {
            _ = try await service().load(timeZone: "America/Denver")
            XCTFail("expected a throw")
        } catch JellyfinError.httpError(let code) {
            XCTAssertEqual(code, 500)
        }
    }
}
