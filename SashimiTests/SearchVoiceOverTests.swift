import SwiftUI
import XCTest
@testable import Sashimi

/// #943: the Apple TV search page and library buttons, read the way VoiceOver does.
@MainActor
final class SearchVoiceOverTests: XCTestCase {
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

    func testTypingIsReadBackAndTheOutcomeSaid() async throws {
        XCTAssertTrue(SessionManager.shared.servers.isEmpty, "another test left a server behind")
        let page = try await show(SearchView())
        func element(_ name: String) -> NSObject? { ScreenReader.elements(in: page).first { $0.accessibilityLabel == name } }
        try await wait("the keyboard is there") { element("H") != nil }
        XCTAssertNotNil(element("Space"))
        XCTAssertNotNil(element("Delete"))

        XCTAssertTrue(try XCTUnwrap(element("H")).accessibilityActivate())
        try await wait("the text is read back") { element("Search")?.accessibilityValue == "H" }
        try await wait("the outcome is said") { self.said.count == 2 }
        XCTAssertEqual(said, ["H", "No results found"])
        XCTAssertTrue(try XCTUnwrap(element("Delete")).accessibilityActivate())
        try await wait("an empty field is said") { self.said.last == "Search field is empty" }
        XCTAssertEqual(ScreenReader.unnamedButtons(in: page), [])
    }

    func testLibraryButtonsSayTheirChoice() async throws {
        let page = try await show(HStack {
            SortMenuButton(currentOption: .dateAdded) { _ in }
            FilterMenuButton(currentFilter: .all, options: [.all]) { _ in }
            AlphabetScrollBar(alphabet: ["A"], selectedLetter: .constant(nil), committedLetter: .constant(nil))
        })
        func element(_ name: String) -> NSObject? { ScreenReader.elements(in: page).first { $0.accessibilityLabel == name } }
        try await wait("the buttons are there") { element("A") != nil }
        XCTAssertEqual(element("Sort")?.accessibilityValue, LibrarySortOption.dateAdded.displayName)
        XCTAssertEqual(element("Filter")?.accessibilityValue, LibraryFilterOption.all.displayName)
        XCTAssertEqual(element("A")?.accessibilityHint, "Jumps to this letter")
    }
}
