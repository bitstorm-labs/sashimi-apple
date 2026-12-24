import SwiftUI
import UIKit
import XCTest
@testable import SashimiMobile

/// #1018: the rail layout (iPad, Mac) hides the navigation bar on every
/// section's root, and a page whose controls live in that bar lost them.
@MainActor
final class RailLibraryToolbarTests: XCTestCase {
    private var window: UIWindow?

    override func setUp() async throws {
        // One a test before this left without a Watchlist has none in the
        // rail, and the page would go back to Home.
        WatchlistStore.shared.reset()
    }

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    /// Shuffle, View, Sort, Filter and the search field are all bar items.
    func testALibraryOpenedFromTheRailShowsItsControls() throws {
        let navigation = try open(.library(id: "movies", name: "Movies", collectionType: "movies")) {
            self.hasControls($0) && $0.topViewController?.navigationItem.searchController != nil
        }

        XCTAssertFalse(navigation.isNavigationBarHidden, "Sort, Filter, View and Shuffle live in the bar")
        let item = try XCTUnwrap(navigation.topViewController?.navigationItem)
        XCTAssertGreaterThan(trailingItemCount(item), 0, "the library's buttons should be in the bar")
        XCTAssertNotNil(item.searchController, "the library's search field should be in the bar")
    }

    /// Add and the Watchlist menu are bar items too.
    func testTheWatchlistOpenedFromTheRailShowsItsControls() throws {
        let navigation = try open(.watchlist, until: hasControls)

        XCTAssertFalse(
            navigation.isNavigationBarHidden,
            "Add and the Watchlist menu live in the bar. Watchlist: \(WatchlistStore.shared.availability), online: \(NetworkMonitor.shared.isOnline)"
        )
        let item = try XCTUnwrap(navigation.topViewController?.navigationItem)
        XCTAssertGreaterThan(trailingItemCount(item), 0)
    }

    /// Home has nothing in the bar: an empty one would push it down.
    func testHomeStaysWithoutABar() throws {
        XCTAssertTrue(try open(.home).isNavigationBarHidden)
    }

    // MARK: - Helpers

    /// Opens `selection` the way the menu bar's ⌘1 does, and returns the
    /// section's navigation controller, once it is `ready` or 10 seconds on.
    private func open(
        _ selection: SidebarSelection, until ready: ((UINavigationController) -> Bool)? = nil
    ) throws -> UINavigationController {
        let controller = UIHostingController(rootView: MainNavigationView().preferredColorScheme(.dark))
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: 1180, height: 820)
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
        spinRunLoop(seconds: 0.5)

        AppCommandCenter.shared.updateRailItems([selection])
        AppCommandCenter.shared.perform(.railSection(1))
        spinRunLoop(seconds: 1)
        let deadline = Date().addingTimeInterval(10)
        while let ready, Date() < deadline {
            if let shown = controller.firstDescendant(ofType: UINavigationController.self), ready(shown) { break }
            spinRunLoop(seconds: 0.1)
        }

        let image = UIGraphicsImageRenderer(bounds: controller.view.bounds).image { _ in
            controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "rail-\(selection.displayName)"
        attachment.lifetime = .keepAlways
        add(attachment)

        return try XCTUnwrap(controller.firstDescendant(ofType: UINavigationController.self))
    }

    private func hasControls(_ navigation: UINavigationController) -> Bool {
        guard !navigation.isNavigationBarHidden, let item = navigation.topViewController?.navigationItem else { return false }
        return trailingItemCount(item) > 0
    }

    private func trailingItemCount(_ item: UINavigationItem) -> Int {
        (item.rightBarButtonItems ?? []).count + item.trailingItemGroups.flatMap(\.barButtonItems).count
    }

    private func spinRunLoop(seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}

private extension UIViewController {
    func firstDescendant<T: UIViewController>(ofType type: T.Type) -> T? {
        for child in children {
            if let match = child as? T ?? child.firstDescendant(ofType: type) { return match }
        }
        return nil
    }
}
