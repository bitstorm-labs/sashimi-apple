import Foundation
import XCTest
@testable import SashimiMobile

/// A Siri / Shortcuts request waits in UserDefaults for the app. One left
/// behind by a crash or a kill must not start playing on some later launch.
@MainActor
final class PendingIntentRouteTests: XCTestCase {
    private let entity = SashimiMediaEntity(
        id: "server:item", title: "The Office", serverID: "server", serverName: "Test Server",
        itemID: "item", mediaType: "Video", year: nil
    )

    private var route: SashimiIntentCoordinator.Route {
        .play(SashimiIntentCoordinator.PlayRequest(id: UUID(), entity: entity))
    }

    func testARecentRequestIsReplayed() throws {
        let saved = Date(timeIntervalSince1970: 1_000_000)
        let route = route
        let data = try XCTUnwrap(SashimiIntentCoordinator.encodePersisted(route, at: saved))
        XCTAssertEqual(SashimiIntentCoordinator.decodePersisted(data, now: saved.addingTimeInterval(30)), route)
    }

    func testAStaleRequestIsDropped() throws {
        let saved = Date(timeIntervalSince1970: 1_000_000)
        let data = try XCTUnwrap(SashimiIntentCoordinator.encodePersisted(route, at: saved))
        let later = saved.addingTimeInterval(SashimiIntentCoordinator.pendingRouteLifetime + 1)
        XCTAssertNil(SashimiIntentCoordinator.decodePersisted(data, now: later))
        XCTAssertNil(SashimiIntentCoordinator.decodePersisted(data, now: saved.addingTimeInterval(-3600)),
                     "dated in the future: the clock moved, its age is unknown")
    }

    /// Earlier builds stored the bare route with no date: its age can't be
    /// told, so it is not replayed.
    func testAnUndatedRequestFromAnEarlierBuildIsDropped() throws {
        let legacy = try JSONEncoder().encode(route)
        XCTAssertNil(SashimiIntentCoordinator.decodePersisted(legacy, now: Date()))
    }

    func testTheCoordinatorDropsAStalePersistedRequestAtLaunch() throws {
        let key = "pendingSashimiIntentRoute"
        let previous = UserDefaults.standard.data(forKey: key)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        let stale = try XCTUnwrap(SashimiIntentCoordinator.encodePersisted(
            route, at: Date().addingTimeInterval(-SashimiIntentCoordinator.pendingRouteLifetime - 60)
        ))
        UserDefaults.standard.set(stale, forKey: key)

        XCTAssertNil(SashimiIntentCoordinator().route)
        XCTAssertNil(UserDefaults.standard.data(forKey: key), "the stale request is cleared, not kept")
    }
}
