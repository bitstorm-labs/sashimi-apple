import SwiftUI
import XCTest
@testable import Sashimi

/// tvOS keeps a navigation title at the top of the screen while the form
/// scrolls through it, so Edit Server draws its own title in the form (#1119).
@MainActor
final class ServerEditTitleTests: XCTestCase {
    func testTheNavigationBarHasButtonsButNoTitle() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let server = ServerConfig(
            id: "server",
            name: "Test Server",
            url: try XCTUnwrap(URL(string: "https://jellyfin.example.com")),
            username: "tester",
            userId: "user"
        )
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: ServerEditView(server: server)
                .environmentObject(SessionManager(restoreOnLaunch: false))
        )
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        // The buttons and the title are set together: once Cancel and Save are
        // in the bar, a title would be too.
        var item: UINavigationItem?
        for _ in 0..<100 {
            if let top = navigationBar(in: window)?.topItem, hasButtons(top) {
                item = top
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let shown = try XCTUnwrap(item, "Cancel and Save never appeared in the navigation bar")
        XCTAssertEqual(shown.title ?? "", "")
    }

    private func hasButtons(_ item: UINavigationItem) -> Bool {
        let leading = item.leadingItemGroups.flatMap(\.barButtonItems) + (item.leftBarButtonItems ?? [])
        let trailing = item.trailingItemGroups.flatMap(\.barButtonItems) + (item.rightBarButtonItems ?? [])
        return !leading.isEmpty && !trailing.isEmpty
    }

    private func navigationBar(in view: UIView) -> UINavigationBar? {
        if let bar = view as? UINavigationBar { return bar }
        return view.subviews.lazy.compactMap { self.navigationBar(in: $0) }.first
    }
}
