import SwiftUI
import XCTest
@testable import Sashimi

/// tvOS keeps a navigation title at the top of the screen while the form
/// scrolls through it, so Edit Server draws its own title in the form (#1119).
@MainActor
final class ServerEditTitleTests: XCTestCase {
    func testEditServerPutsNoTitleInTheNavigationBar() async throws {
        let server = ServerConfig(
            id: "server",
            name: "Test Server",
            url: try XCTUnwrap(URL(string: "https://jellyfin.example.com")),
            username: "tester",
            userId: "user"
        )
        let title = try await navigationBarTitle(
            of: ServerEditView(server: server)
                .environmentObject(SessionManager(restoreOnLaunch: false))
        )
        XCTAssertNil(title)
    }

    /// Without this, the test above would also pass if it could not see titles.
    func testANavigationTitleIsSeenInTheNavigationBar() async throws {
        let title = try await navigationBarTitle(
            of: NavigationStack { ScrollView { Text("Form") }.navigationTitle("Control") }
        )
        XCTAssertEqual(title, "Control")
    }

    /// The title the hosted view puts in its navigation bar, or nil when none
    /// has arrived after two seconds. Throws when there is no bar at all.
    private func navigationBarTitle(of view: some View) async throws -> String? {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        for _ in 0..<40 {
            if let title = navigationBar(in: window)?.topItem?.title, !title.isEmpty { return title }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        _ = try XCTUnwrap(navigationBar(in: window)?.topItem, "The hosted view has no navigation bar")
        return nil
    }

    private func navigationBar(in view: UIView) -> UINavigationBar? {
        if let bar = view as? UINavigationBar { return bar }
        return view.subviews.lazy.compactMap { self.navigationBar(in: $0) }.first
    }
}
