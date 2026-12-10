import XCTest
@testable import Sashimi

/// The Wrapped store against a stubbed server: what shows, and whose year it is.
@MainActor
final class WrappedStoreTests: XCTestCase {
    private let path = "/SashimiLists/Wrapped"
    private let suiteName = "WrappedStoreTests"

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

    private func store(
        _ client: JellyfinClient,
        timeZone: @escaping () -> TimeZone = { .current },
        now: @escaping () -> Date = Date.init
    ) throws -> WrappedStore {
        WrappedStore(
            service: WrappedService(client: client),
            dismissals: WrappedDismissals(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName))),
            timeZone: timeZone,
            now: now
        )
    }

    func testNoServerRouteHidesEverything() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (404, "")
        let store = try store(try client())
        await store.refresh()
        XCTAssertNil(store.wrapped)
        XCTAssertFalse(store.showsEntry)
        XCTAssertFalse(store.showsHomeRow)
    }

    func testAFirstLoadErrorHidesEverything() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (400, "")
        let store = try store(try client())
        await store.refresh()
        XCTAssertNil(store.wrapped)
        XCTAssertFalse(store.showsEntry)
        XCTAssertFalse(store.showsHomeRow)
    }

    /// A blip after the year landed is not "no Wrapped": the year stays.
    func testASameScopeErrorKeepsTheYear() async throws {
        JellyfinRouteStub.sequences["GET \(path)"] = [(200, WrappedFixtures.fullJSON), (400, "")]
        let store = try store(try client())
        await store.refresh()
        await store.refresh()
        XCTAssertEqual(JellyfinRouteStub.requests("GET", path).count, 2)
        XCTAssertEqual(store.wrapped?.episodes, 2237)
        XCTAssertTrue(store.showsEntry)
        XCTAssertTrue(store.showsHomeRow)
    }

    /// A real answer that hides Wrapped (here a 404) still hides it.
    func testASameScopeMissingRouteStillHides() async throws {
        JellyfinRouteStub.sequences["GET \(path)"] = [(200, WrappedFixtures.fullJSON), (404, "")]
        let store = try store(try client())
        await store.refresh()
        await store.refresh()
        XCTAssertNil(store.wrapped)
        XCTAssertFalse(store.showsEntry)
    }

    /// The story on screen never has its year swapped under it; the newer
    /// answer waits for the story to close.
    func testANewerAnswerWaitsForTheStoryToClose() async throws {
        JellyfinRouteStub.sequences["GET \(path)"] = [(200, WrappedFixtures.fullJSON), (200, WrappedFixtures.noShowsJSON)]
        let store = try store(try client())
        await store.refresh()
        store.openStory()
        await store.refresh()
        XCTAssertEqual(store.wrapped?.episodes, 2237, "the open story's year changed under it")
        XCTAssertTrue(store.isStoryPresented)
        store.isStoryPresented = false
        XCTAssertEqual(store.wrapped?.movies, 9)
        XCTAssertNil(store.wrapped?.showOfYear)
    }

    /// A hiding answer that arrives mid-story is held too, then applied.
    func testAClosedAnswerMidStoryHidesOnlyAfterClose() async throws {
        JellyfinRouteStub.sequences["GET \(path)"] = [(200, WrappedFixtures.fullJSON), (200, WrappedFixtures.closedJSON)]
        let store = try store(try client())
        await store.refresh()
        store.openStory()
        await store.refresh()
        XCTAssertTrue(store.showsEntry)
        XCTAssertTrue(store.isStoryPresented)
        store.isStoryPresented = false
        XCTAssertFalse(store.showsEntry)
    }

    /// A deep link, App Intent or Spotlight result closes the open story so
    /// its own cover can present; the held answer lands as the story goes.
    func testCloseStoryForNavigationClosesTheStoryAndLandsTheHeldAnswer() async throws {
        JellyfinRouteStub.sequences["GET \(path)"] = [(200, WrappedFixtures.fullJSON), (200, WrappedFixtures.noShowsJSON)]
        let store = try store(try client())
        await store.refresh()
        store.openStory()
        await store.refresh()
        XCTAssertTrue(store.closeStoryForNavigation(), "the story was open")
        XCTAssertFalse(store.isStoryPresented)
        XCTAssertEqual(store.wrapped?.movies, 9)
        XCTAssertFalse(store.closeStoryForNavigation(), "nothing was open the second time")
    }

    /// Coming back to the app refetches only once the last answer is 15
    /// minutes old; a new user or server always refetches.
    func testAReturnRefetchesOnlyAfterFifteenMinutes() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.fullJSON)
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let client = try client(user: "a")
        let store = try store(client, now: { clock })
        await store.refresh()
        XCTAssertEqual(JellyfinRouteStub.requests("GET", path).count, 1)

        clock += 14 * 60
        await store.refreshOnReturn()
        XCTAssertEqual(JellyfinRouteStub.requests("GET", path).count, 1, "refetched a fresh answer")

        clock += 2 * 60
        await store.refreshOnReturn()
        XCTAssertEqual(JellyfinRouteStub.requests("GET", path).count, 2)

        clock += 60
        await client.configure(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "token", userId: "b")
        await store.refreshOnReturn()
        XCTAssertEqual(JellyfinRouteStub.requests("GET", path).count, 3, "another user must not reuse the throttle")
    }

    /// Nothing landed (a first-load blip): a return tries again at once.
    func testAReturnAfterAFailedLoadRefetches() async throws {
        JellyfinRouteStub.sequences["GET \(path)"] = [(400, ""), (200, WrappedFixtures.fullJSON)]
        let store = try store(try client(), now: { Date(timeIntervalSince1970: 1_800_000_000) })
        await store.refresh()
        await store.refreshOnReturn()
        XCTAssertEqual(JellyfinRouteStub.requests("GET", path).count, 2)
        XCTAssertTrue(store.showsEntry)
    }

    func testResetForgetsAHeldAnswer() async throws {
        JellyfinRouteStub.sequences["GET \(path)"] = [(200, WrappedFixtures.fullJSON), (200, WrappedFixtures.noShowsJSON)]
        let store = try store(try client())
        await store.refresh()
        store.openStory()
        await store.refresh()
        store.reset()
        XCTAssertNil(store.wrapped)
        XCTAssertFalse(store.isStoryPresented)
    }

    func testAClosedWindowHidesEverything() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.closedJSON)
        let store = try store(try client())
        await store.refresh()
        XCTAssertNotNil(store.wrapped)
        XCTAssertFalse(store.showsEntry)
        XCTAssertFalse(store.showsHomeRow)
    }

    func testAnOpenYearShowsTheHomeRowUntilHidden() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.fullJSON)
        let client = try client()
        let store = try store(client)
        await store.refresh()
        XCTAssertTrue(store.showsHomeRow)
        XCTAssertTrue(store.showsEntry)
        let version = store.dismissalVersion
        store.hideHomeRow()
        XCTAssertFalse(store.showsHomeRow)
        XCTAssertTrue(store.showsEntry, "the Settings entry is never dismissed")
        XCTAssertGreaterThan(store.dismissalVersion, version)

        let again = try self.store(client)
        await again.refresh()
        XCTAssertFalse(again.showsHomeRow, "dismissal is remembered for the year")
        XCTAssertTrue(again.showsEntry)
    }

    func testARefreshForThePreviousUserIsDiscarded() async throws {
        let client = try client(user: "a")
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.fullJSON)
        JellyfinRouteStub.delays["GET \(path)"] = 0.5
        let store = try store(client)
        let pending = Task { await store.refresh() }
        for _ in 0..<200 where JellyfinRouteStub.requests("GET", path).isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(JellyfinRouteStub.requests("GET", path).count, 1)
        await client.configure(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "token", userId: "b")
        await pending.value
        XCTAssertNil(store.wrapped, "user B must not see user A's year")
        XCTAssertFalse(store.showsEntry)
    }

    func testARefreshThatLandsAfterResetIsDiscarded() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.fullJSON)
        JellyfinRouteStub.delays["GET \(path)"] = 0.5
        let store = try store(try client())
        let pending = Task { await store.refresh() }
        for _ in 0..<200 where JellyfinRouteStub.requests("GET", path).isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        store.reset()
        await pending.value
        XCTAssertNil(store.wrapped, "a signed-out session's year must not come back")
    }

    func testAnotherUserLosesTheLastOnesStoryBeforeLoading() async throws {
        let client = try client(user: "a")
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.fullJSON)
        let store = try store(client)
        await store.refresh()
        store.openStory()
        XCTAssertTrue(store.isStoryPresented)

        await client.configure(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "token", userId: "b")
        JellyfinRouteStub.routes["GET \(path)"] = (404, "")
        await store.refresh()
        XCTAssertNil(store.wrapped)
        XCTAssertFalse(store.isStoryPresented)
    }

    func testResetClearsTheYearAndClosesTheStory() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.fullJSON)
        let store = try store(try client())
        await store.refresh()
        store.openStory()
        XCTAssertTrue(store.isStoryPresented)
        store.reset()
        XCTAssertNil(store.wrapped)
        XCTAssertFalse(store.isStoryPresented)
    }

    func testOpenStoryNeedsAnEntry() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.closedJSON)
        let store = try store(try client())
        await store.refresh()
        store.openStory()
        XCTAssertFalse(store.isStoryPresented)
    }

    func testRefreshSendsTheDevicesTimeZone() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.fullJSON)
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let store = try store(try client(), timeZone: { tokyo })
        await store.refresh()
        XCTAssertEqual(JellyfinRouteStub.requests("GET", path).last?.query["tz"], "Asia/Tokyo")
    }
}
