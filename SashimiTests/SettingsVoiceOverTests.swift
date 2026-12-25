import SwiftUI
import XCTest
@testable import Sashimi

/// #943: the Apple TV's settings rows and sign-in, read the way VoiceOver does.
@MainActor
final class SettingsVoiceOverTests: XCTestCase {
    private var window: UIWindow?
    private var said: [String] = []

    override func setUp() async throws {
        XCTAssertTrue(ScreenReader.isOn, "no way to read the page")
        Announcement.testObserver = { [weak self] in self?.said.append($0) }
    }

    override func tearDown() async throws {
        Announcement.testObserver = nil
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private func read(_ page: some View, until name: String) async throws -> [NSObject] {
        window?.isHidden = true
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: page)
        window.makeKeyAndVisible()
        self.window = window
        // The limit only ends a hang.
        for _ in 0..<600 where !ScreenReader.elements(in: window).contains(where: { $0.accessibilityLabel?.contains(name) == true }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(ScreenReader.unnamedButtons(in: window), [])
        return ScreenReader.elements(in: window)
    }

    func testSettingsRowsSayWhatIsChosen() async throws {
        let page = try await read(SettingsSection(title: "Playback") {
            SettingsToggleRow(title: "Skips", isOn: .constant(true))
            SettingsToggleRow(title: "Trailers", isOn: .constant(false))
            SettingsPickerOptionRow(title: "High", subtitle: "10 Mbps", isSelected: true) {}
            SettingsPickerOptionRow(title: "Low", isSelected: false) {}
        }, until: "Low")
        func element(_ name: String) throws -> NSObject {
            try XCTUnwrap(page.first { $0.accessibilityLabel == name }, "\(name) in \(page.compactMap(\.accessibilityLabel))")
        }
        XCTAssertEqual(try element("Skips").accessibilityValue, "On")
        XCTAssertEqual(try element("Trailers").accessibilityValue, "Off")
        XCTAssertTrue(try element("High, 10 Mbps").accessibilityTraits.contains(.selected))
        XCTAssertFalse(try element("Low").accessibilityTraits.contains(.selected))
        XCTAssertTrue(try element("Playback").accessibilityTraits.contains(.header))
    }

    /// Every row has the same four buttons: each has to say whose it is.
    func testAHomeRowsButtonsNameTheirRow() async throws {
        let row = HomeRowConfig(id: "l1", type: nil, libraryId: "l1", libraryName: "Films", isVisible: false)
        let page = try await read(HomeScreenRowItem(
            config: row, index: 1, totalCount: 3, isInSideMenu: true, onToggle: {}, onToggleSideMenu: {}, onMoveUp: {}, onMoveDown: {}
        ), until: "Films")
        let labels = page.compactMap(\.accessibilityLabel)
        for name in ["Move Up, Films", "Move Down, Films", "Show Films on Home", "Side menu, Films"] {
            XCTAssertTrue(labels.contains(name), "\(name) in \(labels)")
        }
        XCTAssertEqual(page.first { $0.accessibilityLabel == "Show Films on Home" }?.accessibilityValue, "Off")
    }

    func testASignInErrorIsSaid() async throws {
        _ = try await read(SignInMessage(text: "Wrong password"), until: "Wrong password")
        for _ in 0..<600 where !said.contains("Wrong password") { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(said, ["Wrong password"])
    }

    func testAQuickConnectCodeIsSaidDigitByDigit() {
        XCTAssertEqual(QuickConnectViewModel.Phase.waiting(code: "482913").spoken, "4, 8, 2, 9, 1, 3")
        XCTAssertEqual(QuickConnectViewModel.Phase.expired.spoken, "Code expired")
        XCTAssertNil(QuickConnectViewModel.Phase.requesting.spoken)
    }
}
