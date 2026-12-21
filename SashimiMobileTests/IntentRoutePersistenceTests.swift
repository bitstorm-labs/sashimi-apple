import XCTest
@testable import SashimiMobile

/// What a Siri / Shortcuts request leaves in UserDefaults while the app is
/// away: consuming a route must clear it, and consuming an older one must not
/// clear a newer request. (Staleness and sign-out are in `PendingIntentRouteTests`
/// and `SashimiSpotlightHardeningTests`; routing in `SashimiSiriIntentTests`.)
/// Regression guards.
@MainActor
final class IntentRoutePersistenceTests: XCTestCase {
    private let key = "pendingSashimiIntentRoute"
    private var previous: Data?

    override func setUp() {
        super.setUp()
        previous = UserDefaults.standard.data(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
    }

    override func tearDown() {
        SashimiIntentCoordinator.shared.discardPendingRoute()
        if let previous { UserDefaults.standard.set(previous, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        super.tearDown()
    }

    private func entity(_ id: String) -> SashimiMediaEntity {
        SashimiMediaEntity(
            id: "server:\(id)", title: id, serverID: "server", serverName: "Test Server",
            itemID: id, mediaType: "Movie", year: nil
        )
    }

    func testAConsumedRouteIsNotReplayedByTheNextLaunch() throws {
        let coordinator = SashimiIntentCoordinator()
        coordinator.requestPlay(entity: entity("a"))
        let route = try XCTUnwrap(coordinator.route)
        XCTAssertEqual(SashimiIntentCoordinator().route, route, "a relaunch before consumption replays it")

        coordinator.consume(route)
        XCTAssertNil(UserDefaults.standard.data(forKey: key))
        XCTAssertNil(SashimiIntentCoordinator().route)
    }

    func testConsumingAnOlderRouteKeepsTheNewerOnePersisted() throws {
        let coordinator = SashimiIntentCoordinator()
        coordinator.requestOpen(entity: entity("a"))
        let older = try XCTUnwrap(coordinator.route)
        coordinator.requestOpen(entity: entity("b"))
        let newer = try XCTUnwrap(coordinator.route)

        coordinator.consume(older)

        XCTAssertEqual(coordinator.route, newer)
        XCTAssertEqual(SashimiIntentCoordinator().route, newer)
    }

    func testARouteWrittenByAnotherProcessIsPickedUp() throws {
        let coordinator = SashimiIntentCoordinator()
        XCTAssertNil(coordinator.route)
        let other = SashimiIntentCoordinator.Route.open(.init(id: UUID(), entity: entity("c")))
        let data = try XCTUnwrap(SashimiIntentCoordinator.encodePersisted(other, at: Date()))
        UserDefaults.standard.set(data, forKey: key)

        coordinator.reloadPersistedRoute()

        XCTAssertEqual(coordinator.route, other)
    }
}
