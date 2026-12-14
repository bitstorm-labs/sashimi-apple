import XCTest
@testable import Sashimi

/// tvOS search "Recent" keeps searches the viewer acted on, not every prefix
/// the live search ran while they typed (#942). Server-agnostic: the same
/// screen serves Jellyfin and Plex.
@MainActor
final class SearchHistoryRecordingTests: XCTestCase {
    private let key = "searchHistory"
    private var saved: [String]?

    override func setUp() {
        super.setUp()
        saved = UserDefaults.standard.stringArray(forKey: key)
        SearchHistoryManager.shared.clearHistory()
    }

    override func tearDown() {
        SearchHistoryManager.shared.clearHistory()
        for query in (saved ?? []).reversed() { SearchHistoryManager.shared.addSearch(query) }
        super.tearDown()
    }

    /// Typing "LOVE" runs the live search four times, each with results.
    /// None of those is a recent search until a result is opened.
    func testTypedPrefixesAreNotRecordedUntilAResultIsOpened() {
        let history = SearchHistoryManager.shared
        for prefix in ["L", "LO", "LOV", "LOVE"] {
            history.noteResults(for: prefix, hasResults: true)
        }
        XCTAssertEqual(history.recentSearches, [])

        history.recordOpenedSearch()
        XCTAssertEqual(history.recentSearches, ["LOVE"])
    }

    /// A query that found nothing isn't kept, even if something is opened
    /// later from an earlier one's results.
    func testAQueryWithoutResultsIsNotRecorded() {
        let history = SearchHistoryManager.shared
        history.noteResults(for: "LOVE", hasResults: true)
        history.noteResults(for: "LOVEX", hasResults: false)
        history.recordOpenedSearch()
        XCTAssertEqual(history.recentSearches, [])
    }

    /// The live search itself must not write the history (it ran on every
    /// keystroke and kept each prefix). Checked in the source because the
    /// view's search runs inside SwiftUI state.
    func testTheLiveSearchDoesNotWriteTheHistory() throws {
        let file = TVSeamAuditTests.repoRoot.appendingPathComponent("Sashimi/Views/Library/SearchView.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        let start = try XCTUnwrap(text.range(of: "private func performSearch() async {"))
        let end = try XCTUnwrap(text.range(of: "private func select(", range: start.upperBound..<text.endIndex))
        let body = text[start.upperBound..<end.lowerBound]
        XCTAssertFalse(body.contains("addSearch("), "performSearch records every typed prefix")
    }
}

extension SearchHistoryRecordingTests {
    /// Review M6: leaving the screen (a tab switch, not only Back) forgets
    /// the noted query, so nothing stale can be recorded later.
    func testLeavingSearchForgetsTheNotedQuery() throws {
        let history = SearchHistoryManager.shared
        history.noteResults(for: "LOVE", hasResults: true)
        history.forgetNotedSearch()
        history.recordOpenedSearch()
        XCTAssertEqual(history.recentSearches, [])

        let file = TVSeamAuditTests.repoRoot.appendingPathComponent("Sashimi/Views/Library/SearchView.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains(".onDisappear { historyManager.forgetNotedSearch() }"), "the screen forgets it on disappear")
    }
}
