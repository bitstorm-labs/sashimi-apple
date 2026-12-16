import SwiftUI
import UIKit
import XCTest
@testable import SashimiMobile

/// Settings' readable column (#904) centres the Settings list only. Screens
/// presented over Settings must not inherit its margins: on iPad in landscape
/// they squeezed the Add Server form to a ~150pt strip (#968).
@MainActor
final class SettingsPresentationWidthTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        try await super.tearDown()
    }

    /// Hosts Settings in a window as wide as an iPad's landscape detail area.
    private func host(_ settings: MobileSettingsView) throws -> UIViewController {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1100, height: 820)
        let controller = UIHostingController(
            rootView: NavigationStack { settings }.environmentObject(SessionManager.shared)
        )
        window.rootViewController = controller
        window.makeKeyAndVisible()
        self.window = window
        return controller
    }

    private func waitFor<T>(_ what: @autoclosure () -> String, _ find: () -> T?) async throws -> T {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if let found = find() { return found }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try XCTUnwrap(find(), "Timed out waiting for \(what())")
    }

    private func descendants<V: UIView>(of view: UIView, _ type: V.Type) -> [V] {
        view.subviews.flatMap { [$0 as? V].compactMap { $0 } + descendants(of: $0, type) }
    }

    /// The rows' width beside the width of the list that holds them.
    private func rowAndListWidth(in root: UIView) -> (row: CGFloat, list: CGFloat)? {
        for list in descendants(of: root, UICollectionView.self) {
            if let row = list.visibleCells.map(\.frame.width).max(), row > 0 { return (row, list.bounds.width) }
        }
        return nil
    }

    /// Widths are compared as shares of their list: side margins and safe
    /// areas differ between devices. The squeezed form had under two thirds
    /// of its sheet (160 of 580pt on an iPad).
    func testAddServerFormFillsItsSheet() async throws {
        let controller = try host(MobileSettingsView(showAddServer: true))
        let sheet = try await waitFor("the Add Server sheet") { controller.presentedViewController }
        let widths = try await waitFor("the form's rows") { rowAndListWidth(in: sheet.view) }
        XCTAssertGreaterThan(widths.row / widths.list, 0.8, "the form inherited Settings' column margins: \(widths)")
    }

    /// The fix must not cost Settings its own column.
    func testSettingsListKeepsItsReadableColumn() async throws {
        let controller = try host(MobileSettingsView())
        _ = try await waitFor("a centred column, last seen \(String(describing: rowAndListWidth(in: controller.view)))") {
            rowAndListWidth(in: controller.view).flatMap { $0.row / $0.list < 0.75 ? $0 : nil }
        }
    }
}
