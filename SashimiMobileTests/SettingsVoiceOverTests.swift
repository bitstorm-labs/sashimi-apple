import SwiftUI
import XCTest
@testable import SashimiMobile

/// #943: Settings on iPhone, on screen, read the way VoiceOver reads it.
@MainActor
final class SettingsVoiceOverTests: XCTestCase {
    private struct Server: QuickConnectApprovalClient {
        func isQuickConnectEnabled() async -> Bool { true }
        func authorizeQuickConnect(code: String) async throws -> Bool { code == "123456" }
    }

    private var window: UIWindow?
    private var savedRows: [HomeRowConfig] = []
    private let rowKeys = ["homeRowOrder", "homeRowOrder.unlisted"]
    private var savedRowData: [Any?] = []
    private var said: [String] = []

    override func setUp() async throws {
        XCTAssertTrue(ScreenReader.isOn, "no way to read the page")
        savedRows = HomeRowSettings.shared.rows
        savedRowData = rowKeys.map { UserDefaults.standard.object(forKey: $0) }
        Announcement.testObserver = { [weak self] in self?.said.append($0) }
    }

    override func tearDown() async throws {
        Announcement.testObserver = nil
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        HomeRowSettings.shared.rows = savedRows
        for (key, value) in zip(rowKeys, savedRowData) { UserDefaults.standard.set(value, forKey: key) }
    }

    private func show(_ page: some View) async throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        self.window = window
        try await ScreenReader.present(page, in: window)
        return window
    }

    /// The limit only ends a hang.
    private func wait(_ what: String, until isTrue: () -> Bool) async throws {
        for _ in 0..<600 where !isTrue() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(isTrue(), what)
    }

    func testAHomeRowIsSwitchedAndMovedWithoutDragging() async throws {
        let settings = HomeRowSettings.shared
        let first = try XCTUnwrap(settings.rows.first), second = try XCTUnwrap(settings.rows.dropFirst().first)
        let page = try await show(NavigationStack { HomeRowOrderView() })
        func element(_ name: String) -> NSObject? {
            ScreenReader.elements(in: page).first { $0.accessibilityLabel == name }
        }
        let switchName = "Show \(first.displayName) on Home"
        try await wait("the rows are listed") { element(switchName) != nil }
        XCTAssertEqual(ScreenReader.unnamedButtons(in: page), [])
        XCTAssertFalse(ScreenReader.elements(in: page).contains { $0.accessibilityLabel?.contains("line.3") == true })

        let before = first.isEnabled
        XCTAssertEqual(element(switchName)?.accessibilityValue, before ? "On" : "Off")
        XCTAssertTrue(try XCTUnwrap(element(switchName)).accessibilityActivate())
        XCTAssertEqual(settings.rows.first?.isEnabled, !before)
        try await wait("the switch says so") { element(switchName)?.accessibilityValue == (before ? "Off" : "On") }

        let name = try XCTUnwrap(ScreenReader.elements(in: page).first {
            $0.accessibilityLabel?.hasPrefix(first.displayName) == true && $0.accessibilityCustomActions?.isEmpty == false
        })
        XCTAssertFalse(try XCTUnwrap(name.accessibilityCustomActions).contains { $0.name == "Move Up" }, "nothing above the first row")
        let down = try XCTUnwrap(name.accessibilityCustomActions?.first { $0.name == "Move Down" })
        XCTAssertEqual(down.actionHandler?(down), true)
        // Rows the page leaves out (Requests) travel with the row they follow.
        let shown = settings.rows.map(\.id).filter { [first.id, second.id].contains($0) }
        XCTAssertEqual(shown, [second.id, first.id])
        XCTAssertTrue(said.last?.hasPrefix("\(first.displayName), Item 2 of ") == true, "\(said)")
    }

    func testTheAnswerToATVCodeIsSaid() async throws {
        for (code, answer) in [("123456", "TV signed in"), ("999999", QuickConnectApprovalViewModel.notFoundMessage)] {
            let model = QuickConnectApprovalViewModel(client: Server())
            let page = try await show(NavigationStack { MobileQuickConnectApprovalView(model: model, userName: "Ada", serverName: "Home") })
            try await wait("the page is up") { ScreenReader.elements(in: page).contains { $0.accessibilityLabel == "Approve" } }
            model.code = code
            await model.approve()
            try await wait("\(answer) is said, not \(said)") { said.contains(answer) }
            window?.isHidden = true
        }
    }
}
