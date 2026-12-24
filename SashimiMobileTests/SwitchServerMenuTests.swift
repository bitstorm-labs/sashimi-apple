import SwiftUI
import XCTest
@testable import SashimiMobile

/// #1177: the account menu of iPhone, iPad and Mac, with one server saved
/// under two addresses. `SwitchServerAddressTests` covers the text itself.
final class SwitchServerMenuTests: ProgressReportTestCase {
    func testEntriesThatReadTheSameShowTheirAddressUnderneath() async throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("a menu can't be opened from code") }
        try await sessions.login(
            serverURL: XCTUnwrap(URL(string: "http://report.stub:8096")), username: "me", password: "pw")
        XCTAssertEqual(Set(sessions.servers.map { ServerSwitcherText.label(for: $0) }).count, 1)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Menu("Sashimi") { AccountMenuItems {} })
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        try await wait("the menu's button") { Self.button(in: window) != nil }
        Self.button(in: window)?.performPrimaryAction()
        func seen() -> [UIView] { scene.windows.flatMap(Self.views) }
        try await wait("the menu") { seen().contains { ($0 as? UILabel)?.text == "report.stub:8096" } }

        let texts = seen().compactMap { ($0 as? UILabel)?.text }
        XCTAssertTrue(texts.contains("report.stub"), "\(texts)")
        let read = seen().compactMap(\.accessibilityLabel)
        let title = ServerSwitcherText.label(for: try XCTUnwrap(sessions.servers.first))
        XCTAssertTrue(read.contains("\(title) · report.stub:8096"), "\(read)")
    }

    private static func views(in view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }

    private static func button(in window: UIWindow) -> UIButton? {
        views(in: window).lazy.compactMap { $0 as? UIButton }.first
    }
}
