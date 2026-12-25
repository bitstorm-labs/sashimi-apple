import SwiftUI
import UIKit
import XCTest
@testable import SashimiMobile

/// #126: on iPad the Search tab's query lives in MainNavigationView's header
/// field, not in the system search field.
@MainActor
final class IPadHeaderSearchTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    /// ⌘F opens Search from anywhere on the rail and the header field replaces
    /// the system `.searchable` one.
    func testOpeningSearchShowsOnlyTheHeaderField() throws {
        let hosted = host(MainNavigationView(), size: CGSize(width: 1180, height: 820))
        spinRunLoop(seconds: 0.5)

        XCTAssertTrue(AppCommandCenter.shared.isEnabled(.search), "the rail should offer Search")
        AppCommandCenter.shared.perform(.search)
        // A busy runner took longer than the half second this used to wait.
        for _ in 0..<100 where hosted.view.allSubviews(ofType: UITextField.self).isEmpty {
            spinRunLoop(seconds: 0.1)
        }
        spinRunLoop(seconds: 0.5)

        let fields = hosted.view.allSubviews(ofType: UITextField.self)
        let field = try XCTUnwrap(fields.first, "The Search tab should put a text field in the header")
        XCTAssertEqual(fields.count, 1, "iPad Search should show only the header field, not .searchable")
        XCTAssertEqual(field.text, "")
        XCTAssertEqual(field.placeholder ?? field.attributedPlaceholder?.string, HeaderSearchField.placeholder)

        saveRender(of: hosted.view, named: "ipad-search-header-idle")
    }

    // MARK: - Helpers

    @discardableResult
    private func host<Content: View>(_ content: Content, size: CGSize) -> UIViewController {
        let controller = UIHostingController(rootView: content.preferredColorScheme(.dark))
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
        spinRunLoop(seconds: 0.2)
        return controller
    }

    private func spinRunLoop(seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func saveRender(of view: UIView, named name: String, directory: String? = nil) {
        guard let directory = directory ?? ProcessInfo.processInfo.environment["SASHIMI_RENDER_DIR"] else {
            return
        }
        let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")
        XCTAssertNoThrow(try image.pngData()?.write(to: url))
    }
}

private extension UIView {
    func allSubviews<T: UIView>(ofType type: T.Type) -> [T] {
        subviews.flatMap { subview -> [T] in
            let own: [T] = (subview as? T).map { [$0] } ?? []
            return own + subview.allSubviews(ofType: type)
        }
    }
}
