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

    private func store(_ client: JellyfinClient, timeZone: @escaping () -> TimeZone = { .current }) throws -> WrappedStore {
        WrappedStore(
            service: WrappedService(client: client),
            dismissals: WrappedDismissals(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName))),
            timeZone: timeZone
        )
    }

    func testNoServerRouteHidesEverything() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (404, "")
        let store = try store(try client())
        await store.refresh()
        XCTAssertNil(store.wrapped)
        XCTAssertFalse(store.showsEntry)
        XCTAssertFalse(store.showsBanner)
    }

    func testAnErrorHidesEverything() async throws {
        JellyfinRouteStub.sequences["GET \(path)"] = [(200, WrappedFixtures.fullJSON), (500, "")]
        let store = try store(try client())
        await store.refresh()
        XCTAssertTrue(store.showsEntry)
        await store.refresh()
        XCTAssertNil(store.wrapped)
        XCTAssertFalse(store.showsEntry)
        XCTAssertFalse(store.showsBanner)
    }

    func testAClosedWindowHidesEverything() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.closedJSON)
        let store = try store(try client())
        await store.refresh()
        XCTAssertNotNil(store.wrapped)
        XCTAssertFalse(store.showsEntry)
        XCTAssertFalse(store.showsBanner)
    }

    func testAnOpenYearShowsTheBannerUntilDismissed() async throws {
        JellyfinRouteStub.routes["GET \(path)"] = (200, WrappedFixtures.fullJSON)
        let client = try client()
        let store = try store(client)
        await store.refresh()
        XCTAssertTrue(store.showsBanner)
        XCTAssertTrue(store.showsEntry)
        let version = store.dismissalVersion
        store.dismissBanner()
        XCTAssertFalse(store.showsBanner)
        XCTAssertTrue(store.showsEntry, "the Settings entry is never dismissed")
        XCTAssertGreaterThan(store.dismissalVersion, version)

        let again = try self.store(client)
        await again.refresh()
        XCTAssertFalse(again.showsBanner, "dismissal is remembered for the year")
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
