import XCTest
@testable import SashimiMobile

/// #996: iPhone, iPad and Mac fixes that are plain rules, tested here
/// without a server.
@MainActor
final class MobileAuditFixesTests: XCTestCase {
    // MARK: Info.plist

    /// Without a purpose string the system's local-network prompt says
    /// nothing about why the app asks (tvOS has always had one).
    func testTheLocalNetworkPromptHasAPurpose() throws {
        let purpose = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String)
        XCTAssertFalse(purpose.isEmpty)
        for language in ["es", "de", "fr", "pt-BR", "ja"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), language)
            let bundle = try XCTUnwrap(Bundle(path: path))
            let translated = bundle.localizedString(forKey: "NSLocalNetworkUsageDescription", value: nil, table: "InfoPlist")
            XCTAssertNotEqual(translated, "NSLocalNetworkUsageDescription", "\(language) has no translation")
        }
    }

    // MARK: Side menu

    private let movies = SidebarSelection.library(id: "movies", name: "Movies", collectionType: "movies")
    private var rail: [SidebarSelection] { [.home, .search, .finTV, movies, .lists, .settings] }

    func testASectionStillInTheRailStays() {
        XCTAssertEqual(SidebarSelection.kept(movies, railItems: rail), movies)
        XCTAssertEqual(SidebarSelection.kept(.finTV, railItems: rail), .finTV)
        XCTAssertEqual(SidebarSelection.kept(.settings, railItems: rail), .settings)
    }

    /// Hiding the library (or SashimiTV) you are on left a selection that
    /// was in no rail: nothing highlighted, and a page the menu no longer offers.
    func testAHiddenLibraryGoesHome() {
        let hidden = rail.filter { $0 != movies }
        XCTAssertEqual(SidebarSelection.kept(movies, railItems: hidden), .home)
    }

    func testHiddenSashimiTVGoesHome() {
        XCTAssertEqual(SidebarSelection.kept(.finTV, railItems: rail.filter { $0 != .finTV }), .home)
    }

    func testRequestsLeavingTheRailStillGoesHome() {
        XCTAssertEqual(SidebarSelection.kept(.requests, railItems: rail), .home)
    }

    // MARK: Watchlist

    private func tile(tag: Watchlist.MissingTag?) -> WatchlistTile {
        WatchlistTile(entry: WatchlistEntry(id: "e1", kind: .movie, title: "Sinners", ids: WatchlistIds(tmdb: "1")),
                      libraryItem: nil, missingTag: tag)
    }

    /// VoiceOver read "Sinners, " with nothing after the comma.
    func testAnUntaggedPosterIsReadAsItsTitleAlone() {
        XCTAssertEqual(WatchlistTileView.accessibilityLabel(for: tile(tag: nil)), "Sinners")
    }

    func testATaggedPosterIsReadWithItsTag() {
        XCTAssertEqual(
            WatchlistTileView.accessibilityLabel(for: tile(tag: .notOnServer)),
            "Sinners, \(Watchlist.MissingTag.notOnServer.label)"
        )
    }

    // MARK: Recent searches

    /// Results still on screen from the previous query ("star") must not
    /// put a query that found nothing ("starzzz") into Recent Searches.
    func testAQueryIsRecordedOnlyWithItsOwnResults() {
        XCTAssertFalse(SearchHistoryCommit.shouldRecord(
            query: "starzzz", currentQuery: "starzzz", resultsQuery: "star", hasResults: true
        ))
        XCTAssertTrue(SearchHistoryCommit.shouldRecord(
            query: "star", currentQuery: "star", resultsQuery: "star", hasResults: true
        ))
    }

    func testNoResultsOrAMovedOnQueryIsNotRecorded() {
        XCTAssertFalse(SearchHistoryCommit.shouldRecord(query: "star", currentQuery: "star", resultsQuery: "star", hasResults: false))
        XCTAssertFalse(SearchHistoryCommit.shouldRecord(query: "star", currentQuery: "stark", resultsQuery: "star", hasResults: true))
        XCTAssertFalse(SearchHistoryCommit.shouldRecord(query: "", currentQuery: "", resultsQuery: "", hasResults: true))
    }

    // MARK: Player speed

    /// The Speed pill used to set AVPlayer directly, so the view model still
    /// held 1× and a quality change or the next episode dropped the speed.
    func testTheSpeedPillGoesThroughTheViewModel() {
        let viewModel = PlayerViewModel()
        MobilePlayerPillRow.applySpeed(1.5, to: viewModel)
        XCTAssertEqual(viewModel.sessionPlaybackSpeed, 1.5)
    }
}
