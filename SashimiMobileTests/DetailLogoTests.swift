import SwiftUI
import XCTest
@testable import SashimiMobile

@MainActor
final class DetailLogoTests: XCTestCase {
    /// #1100: a movie with no logo on the server had no title on its page.
    func testTheTitleIsShownWhenTheLogoDoesNotLoad() async throws {
        let shown = expectation(description: "the title as text")
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:1/no-logo-\(UUID().uuidString)"))
        let logo = DetailLogo(url: url, serverID: nil, maxSize: CGSize(width: 300, height: 100)) {
            Text("Movie").onAppear { shown.fulfill() }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: logo)
        window.isHidden = false
        defer { window.isHidden = true }

        await fulfillment(of: [shown], timeout: 20)
    }
}
