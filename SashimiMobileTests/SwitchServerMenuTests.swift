import SwiftUI
import XCTest
@testable import SashimiMobile

/// #1177: the account menu of iPhone, iPad and Mac, with one server saved
/// under two addresses. `SwitchServerAddressTests` covers the text itself.
final class SwitchServerMenuTests: ProgressReportTestCase {
    func testEntriesThatReadTheSameShowTheirAddressUnderneath() async throws {
        try await sessions.login(
            serverURL: XCTUnwrap(URL(string: "http://report.stub:8096")), username: "me", password: "pw")
        XCTAssertEqual(Set(sessions.servers.map { ServerSwitcherText.label(for: $0) }).count, 1)

        let texts = try await textsOfMenu(until: "report.stub:8096") { AccountMenuItems {} }

        XCTAssertTrue(texts.contains("report.stub"), "\(texts)")
    }

    func testALongAddressIsCutUnlessVoiceOverReadsIt() async throws {
        let long = "media.library-of-long-winter-evenings.example/jellyfin"
        let servers = try ["home.example", long].map {
            ServerConfig(id: $0, name: "House", url: try XCTUnwrap(URL(string: "https://" + $0)), username: "maple", userId: "u")
        }
        let entry = try XCTUnwrap(ServerSwitcherText.entries(for: servers).last)
        let cut = try XCTUnwrap(entry.shownAddress)
        XCTAssertNotEqual(cut, long)

        let shown = try await textsOfMenu(until: cut) { ServerMenuItem(entry: entry, isActive: true, readsInFull: false) {} }
        XCTAssertFalse(shown.contains(long))
        let read = try await textsOfMenu(until: long) { ServerMenuItem(entry: entry, isActive: true, readsInFull: true) {} }
        XCTAssertFalse(read.contains(cut))
    }

    /// Opens a menu of these items and returns what it says, once it says `text`.
    private func textsOfMenu(until text: String, @ViewBuilder items: () -> some View) async throws -> [String] {
        guard #available(iOS 17.4, *) else { throw XCTSkip("a menu can't be opened from code") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let content = items()
        window.rootViewController = UIHostingController(rootView: Menu("Sashimi") { content })
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.windowScene = nil
        }
        try await wait("the menu's button") { Self.button(in: window) != nil }
        Self.button(in: window)?.performPrimaryAction()
        func texts() -> [String] { scene.windows.filter { !$0.isHidden }.flatMap(Self.views).compactMap { ($0 as? UILabel)?.text } }
        try await wait("the menu says \(text)") { texts().contains(text) }
        return texts()
    }

    private static func views(in view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }

    private static func button(in window: UIWindow) -> UIButton? {
        views(in: window).lazy.compactMap { $0 as? UIButton }.first
    }
}
