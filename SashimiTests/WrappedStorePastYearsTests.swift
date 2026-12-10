import XCTest
@testable import Sashimi

/// The Wrapped store's earlier years (a past year's Home card) against a
/// stubbed server: what plays, what's kept, and whose year it is.
@MainActor
final class WrappedStorePastYearsTests: XCTestCase {
    private let path = "/SashimiLists/Wrapped"
    private let suiteName = "WrappedStorePastYearsTests"

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        UserDefaults().removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func client(user: String = "me") throws -> JellyfinClient {
        JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "token", userId: user)
    }

    private func store(_ client: JellyfinClient) throws -> WrappedStore {
        WrappedStore(
            service: WrappedService(client: client),
            dismissals: WrappedDismissals(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        )
    }

    /// Waits for the stub to have seen `count` Wrapped requests.
    private func waitForRequests(_ count: Int) async throws {
        for _ in 0..<200 where JellyfinRouteStub.requests("GET", path).count < count {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(JellyfinRouteStub.requests("GET", path).count, count)
    }

    /// A past year's card fetches that year, plays it, and keeps it for the
    /// session: opening it again sends nothing.
    func testAPastYearIsFetchedOnceAndPlays() async throws {
        JellyfinRouteStub.sequences["GET \(path)"] = [(200, WrappedFixtures.withPastYearsJSON),
                                                      (200, WrappedFixtures.pastYearJSON)]
        let store = try store(try client())
        await store.refresh()
        await store.openStory(year: 2025)
        XCTAssertTrue(store.isStoryPresented)
        XCTAssertEqual(store.storyWrapped?.year, 2025)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", path).last?.query["year"], "2025")
        XCTAssertEqual(store.wrapped?.year, 2026, "this year's Wrapped (row, Settings) is untouched")

        store.isStoryPresented = false
        await store.openStory(year: 2025)
        XCTAssertTrue(store.isStoryPresented)
        XCTAssertEqual(store.storyWrapped?.year, 2025)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", path).count, 2, "the cached year was fetched again")
    }

    /// This year's card (and Settings) still play this year after a past one.
    func testOpeningThisYearAfterAPastYearPlaysThisYear() async throws {
        JellyfinRouteStub.sequences["GET \(path)"] = [(200, WrappedFixtures.withPastYearsJSON),
                                                      (200, WrappedFixtures.pastYearJSON)]
        let store = try store(try client())
        await store.refresh()
        await store.openStory(year: 2025)
        store.isStoryPresented = false
        store.openStory()
        XCTAssertEqual(store.storyWrapped?.year, 2026)
        await store.openStory(year: 2026)
        XCTAssertEqual(store.storyWrapped?.year, 2026)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", path).count, 2, "this year is never refetched by its card")
    }

    /// A failed fetch shows nothing and leaves nothing cached.
    func testAFailedPastYearShowsNothing() async throws {
        JellyfinRouteStub.sequences["GET \(path)"] = [(200, WrappedFixtures.withPastYearsJSON), (400, ""),
                                                      (200, WrappedFixtures.pastYearJSON)]
        let store = try store(try client())
        await store.refresh()
        await store.openStory(year: 2025)
        XCTAssertFalse(store.isStoryPresented)
        await store.openStory(year: 2025)
        XCTAssertTrue(store.isStoryPresented, "a failure must not stick")
        XCTAssertEqual(store.storyWrapped?.year, 2025)
    }

    /// A server that ignores `year` answers with this year: that is not 2025's story.
    func testAnAnswerForAnotherYearIsNotPlayed() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.withPastYearsJSON)
        let store = try store(try client())
        await store.refresh()
        await store.openStory(year: 2025)
        XCTAssertFalse(store.isStoryPresented)
    }

    /// A past year that lands after the user switched belongs to nobody: not
    /// played, not cached for the new user.
    func testAPastYearForThePreviousUserIsDropped() async throws {
        let client = try client(user: "a")
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.withPastYearsJSON)
        let store = try store(client)
        await store.refresh()

        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.pastYearJSON)
        JellyfinRouteStub.delays["GET \(path)"] = 0.5
        let pending = Task { await store.openStory(year: 2025) }
        try await waitForRequests(2)
        await client.configure(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "token", userId: "b")
        await pending.value
        XCTAssertFalse(store.isStoryPresented, "user B must not see user A's 2025")
        XCTAssertNil(store.pastYears[2025], "user A's 2025 was kept")
        XCTAssertNotEqual(store.storyWrapped?.year, 2025)

        JellyfinRouteStub.delays["GET \(path)"] = 0
        JellyfinRouteStub.sequences["GET \(path)"] = [(200, WrappedFixtures.withPastYearsJSON),
                                                      (200, WrappedFixtures.pastYearJSON)]
        await store.refresh()
        await store.openStory(year: 2025)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", path).count, 4, "user A's 2025 was cached for user B")
    }

    func testAPastYearThatLandsAfterResetIsDropped() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.withPastYearsJSON)
        let store = try store(try client())
        await store.refresh()
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.pastYearJSON)
        JellyfinRouteStub.delays["GET \(path)"] = 0.5
        let pending = Task { await store.openStory(year: 2025) }
        try await waitForRequests(2)
        store.reset()
        await pending.value
        XCTAssertFalse(store.isStoryPresented)
        XCTAssertNil(store.pastYears[2025])
        XCTAssertNil(store.storyWrapped)
    }

    /// Two taps in a row: only the last card's story opens.
    func testOnlyTheLastTappedYearOpens() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.withPastYearsJSON)
        let store = try store(try client())
        await store.refresh()
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.pastYearJSON)
        JellyfinRouteStub.delays["GET \(path)"] = 0.5
        let pending = Task { await store.openStory(year: 2025) }
        try await waitForRequests(2)
        store.openStory()
        XCTAssertEqual(store.storyWrapped?.year, 2026)
        await pending.value
        XCTAssertEqual(store.storyWrapped?.year, 2026, "a late 2025 replaced the story on screen")
    }
}
