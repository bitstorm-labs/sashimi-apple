import SwiftUI
import XCTest
@testable import Sashimi

/// #1177: entries that would read the same in Switch Server also show their
/// address.
@MainActor
final class SwitchServerAddressTests: XCTestCase {
    func testOnlyEntriesThatReadTheSameShowTheirAddress() throws {
        let entries = ServerSwitcherText.entries(for: [
            try server("a", "http://home.example:8096"),
            try server("b", "https://media.example/jellyfin/"),
            try server("c", "https://media.example/jellyfin", user: "birch"),
            try server("d", "http://den.example:8096", name: "Den"),
        ])

        XCTAssertEqual(entries.map(\.title), ["House · maple", "House · maple", "House · birch", "Den · maple"])
        XCTAssertEqual(entries.map(\.shownAddress), ["home.example:8096", "media.example/jellyfin", nil, nil])
        XCTAssertEqual(entries.map(\.oneLine), [
            "House · maple · home.example:8096", "House · maple · media.example/jellyfin", "House · birch", "Den · maple",
        ])
    }

    func testTheSchemeStaysWhereItIsTheOnlyDifference() throws {
        XCTAssertEqual(try shown("http://home.example", "https://home.example", "https://away.example"),
                       ["http://home.example", "https://home.example", "away.example"])
    }

    func testALongAddressIsCutInTheMiddleAndReadInFull() throws {
        let long = "media.library-of-long-winter-evenings.example/jellyfin"
        let entries = ServerSwitcherText.entries(for: [
            try server("a", "https://home.example"), try server("b", "https://" + long),
        ])

        XCTAssertEqual(entries[1].shownAddress, "media.library-of-lon…gs.example/jellyfin")
        XCTAssertEqual(entries[1].oneLine, "House · maple · " + long)
    }

    func testAddressesThatLookTheSameOnceCutAreShownInFull() throws {
        let one = "media.library-of-long-winter-evenings.example/jellyfin"
        let other = "media.library-of-long-summer-evenings.example/jellyfin"
        XCTAssertEqual(try shown("https://" + one, "https://" + other), [one, other])
    }

    func testAPasswordInTheAddressIsNeverShown() throws {
        let secret = try server("a", "https://me:secret@home.example")
        XCTAssertEqual(ServerSwitcherText.detail(for: secret), "https://home.example")
        XCTAssertEqual(try shown("https://me:secret@home.example", "https://away.example"), ["home.example", "away.example"])
    }

    /// The Apple TV dialog itself, whose buttons are one line.
    func testTheDialogNamesTheAddressAfterTheName() async throws {
        let servers = [
            try server("a", "http://home.example:8096"), try server("b", "https://media.example/jellyfin"),
            try server("d", "http://den.example:8096", name: "Den"),
        ]
        let session = SessionManager(restoreOnLaunch: false, initialServers: servers,
                                     initialActiveServerId: "a", initialDefaultServerId: "a")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: Dialog(switcher: ServerSwitcherModel(session: session)).environmentObject(session)
        )
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        var dialog: UIAlertController? { window.rootViewController?.presentedViewController as? UIAlertController }
        let end = ContinuousClock.now + .seconds(15)
        while dialog == nil, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }

        XCTAssertEqual(try XCTUnwrap(dialog).actions.prefix(3).map(\.title), [
            "✓ House · maple · home.example:8096", "House · maple · media.example/jellyfin", "Den · maple",
        ])
    }

    private struct Dialog: View {
        let switcher: ServerSwitcherModel
        @State private var isOpen = false

        var body: some View {
            Button("maple") {}
                .confirmationDialog("Switch Server", isPresented: $isOpen, titleVisibility: .visible) {
                    ServerSwitcherActions(switcher: switcher) {}
                }
                .onAppear { isOpen = true }
        }
    }

    private func shown(_ addresses: String...) throws -> [String?] {
        let servers = try addresses.map { try server($0, $0) }
        return ServerSwitcherText.entries(for: servers).map(\.shownAddress)
    }

    private func server(_ id: String, _ address: String, name: String = "House", user: String = "maple") throws -> ServerConfig {
        ServerConfig(id: id, name: name, url: try XCTUnwrap(URL(string: address)), username: user, userId: "u")
    }
}
