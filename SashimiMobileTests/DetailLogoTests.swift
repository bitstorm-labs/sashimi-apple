import SwiftUI
import XCTest
@testable import SashimiMobile

@MainActor
final class DetailLogoTests: XCTestCase {
    /// #1100: a movie with no logo on the server had no title on its page.
    func testTheTitleTakesTheLogosPlaceWhenItDoesNotLoad() async throws {
        let height = try await fallbackHeight(title: "Movie", size: .large)
        XCTAssertGreaterThan(height, 20)
        XCTAssertLessThan(height, 100, "no gap where the logo would have been")
    }

    /// The logo's 100 points don't hold a long name at the largest text size:
    /// the page makes room for it, and nothing is drawn over what follows.
    func testALongTitleAtTheLargestTextSizeGetsTheHeightItNeeds() async throws {
        let title = "The Extraordinarily Long Voyage Home of Everyone Who Was Ever on That Ship: Part Two"
        let height = try await fallbackHeight(title: title, size: .accessibility5)
        let needed = UIHostingController(
            rootView: Text(title).font(Self.font).frame(maxWidth: 300, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .environment(\.dynamicTypeSize, .accessibility5)
        ).sizeThatFits(in: Self.page).height

        XCTAssertGreaterThan(needed, 100)
        XCTAssertEqual(height, needed, accuracy: 1)
    }

    private static let font = MobileTypography.scaled(28, weight: .bold)
    private static let page = CGSize(width: 800, height: CGFloat.greatestFiniteMagnitude)

    /// The height the page gives a logo that failed to load.
    private func fallbackHeight(title: String, size: DynamicTypeSize) async throws -> CGFloat {
        // Fails at once, as a server's 404 does. An address nobody answers
        // doesn't: the image session waits for a connection.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("no-logo-\(UUID().uuidString).png")
        var height: CGFloat = 0
        let logo = DetailLogo(
            url: url, serverID: nil, maxSize: CGSize(width: 300, height: 100),
            title: title, font: Self.font, color: .white
        )
        // In a scroll view, as on the page: its content has the height it asks for.
        let page = ScrollView {
            logo
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .environment(\.dynamicTypeSize, size)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 800, height: 1000)
        window.rootViewController = UIHostingController(rootView: page)
        window.isHidden = false
        defer { window.isHidden = true }

        // 100 points are held while the logo may still come.
        for _ in 0..<100 where height == 0 || height == 100 { try await Task.sleep(for: .milliseconds(100)) }
        return height
    }
}
