import AVKit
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

    // MARK: Side menu, continued

    /// A Siri or Shortcuts search opens Search even when it is hidden.
    func testSearchStaysEvenWhenHiddenFromTheMenu() {
        XCTAssertEqual(SidebarSelection.kept(.search, railItems: rail.filter { $0 != .search }), .search)
    }

    /// A library renamed on the server is still the section being shown.
    func testARenamedLibraryStays() {
        let renamed = SidebarSelection.library(id: "movies", name: "Films", collectionType: "movies")
        XCTAssertEqual(SidebarSelection.kept(movies, railItems: [.home, renamed, .settings]), movies)
    }

    // MARK: Season chips

    /// Season 3 tapped, then Season 2: 3's episodes landing last must not
    /// fill the list under the Season 2 chip.
    func testOnlyTheSelectedSeasonFillsTheList() {
        XCTAssertFalse(SeasonEpisodesLoad.applies(loadedSeasonID: "s3", selectedSeasonID: "s2"))
        XCTAssertTrue(SeasonEpisodesLoad.applies(loadedSeasonID: "s2", selectedSeasonID: "s2"))
        XCTAssertFalse(SeasonEpisodesLoad.applies(loadedSeasonID: "s2", selectedSeasonID: nil))
    }

    // MARK: Picture in Picture

    /// PiP closed with its X while the app is in the background: nothing will
    /// bring the player back, so it stops (and reports) as leaving the app does.
    func testClosingPictureInPictureInTheBackgroundStops() {
        XCTAssertTrue(PlayerBackgroundPolicy.stopsWhenPictureInPictureEnds(
            restored: false, appIsInBackground: true, isMac: false))
    }

    /// Restoring PiP brings the app forward: the player carries on.
    func testRestoringPictureInPictureKeepsPlaying() {
        XCTAssertFalse(PlayerBackgroundPolicy.stopsWhenPictureInPictureEnds(
            restored: false, appIsInBackground: false, isMac: false))
    }

    /// The restore button can report the stop before the app is in front;
    /// that must not stop the player the viewer is bringing back.
    func testRestoreReportedInTheBackgroundKeepsPlaying() {
        XCTAssertFalse(PlayerBackgroundPolicy.stopsWhenPictureInPictureEnds(
            restored: true, appIsInBackground: true, isMac: false))
    }

    func testTheMacKeepsThePlayerWhenPictureInPictureEnds() {
        XCTAssertFalse(PlayerBackgroundPolicy.stopsWhenPictureInPictureEnds(
            restored: false, appIsInBackground: true, isMac: true))
    }

    /// AVKit's restore callback marks the stop that follows as a restore;
    /// the next PiP starts clean, so a later X is still a close.
    func testThePictureInPictureModelTellsRestoreFromClose() throws {
        let model = PictureInPictureModel()
        let layer = AVPlayerLayer(player: AVPlayer())
        guard let controller = AVPictureInPictureController(playerLayer: layer) else {
            throw XCTSkip("Picture in Picture is not available here")
        }
        model.pictureInPictureControllerWillStartPictureInPicture(controller)
        var completed = false
        model.pictureInPictureController(
            controller, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler: { completed = $0 })
        model.pictureInPictureControllerDidStopPictureInPicture(controller)
        XCTAssertTrue(completed)
        XCTAssertTrue(model.endedByRestore)
        XCTAssertFalse(model.isActive)

        model.pictureInPictureControllerWillStartPictureInPicture(controller)
        model.pictureInPictureControllerDidStopPictureInPicture(controller)
        XCTAssertFalse(model.endedByRestore, "Closed with the X")
    }

    // MARK: Offline show page

    /// Before the store is read, empty means "not read yet"; after, it means
    /// the downloads are gone and the page says so (it stayed blank).
    func testTheOfflineLibraryKnowsWhenItHasBeenRead() {
        let library = OfflineLibrary()
        XCTAssertFalse(library.hasLoaded)
        library.reload()
        XCTAssertTrue(library.hasLoaded)
    }

    // MARK: Library list

    private struct Unreachable: Error {}

    private let library = JellyfinLibrary(id: "movies", name: "Movies", collectionType: "movies", imageTags: nil)

    func testAFailedLibraryLoadIsShownNotSwallowed() async {
        let model = LibraryViewsModel()
        await model.load { throw Unreachable() }
        XCTAssertTrue(model.loadFailed)
        XCTAssertTrue(model.libraries.isEmpty)
    }

    func testRetryingClearsTheFailureAndKeepsWhatLoaded() async {
        let model = LibraryViewsModel()
        let list = [library]
        await model.load { list }
        await model.load { throw Unreachable() }
        XCTAssertTrue(model.loadFailed)
        XCTAssertEqual(model.libraries.map(\.id), ["movies"], "a failed refresh keeps the list")
        await model.load { list }
        XCTAssertFalse(model.loadFailed)
    }

    func testACancelledLoadIsNotAFailure() async {
        let model = LibraryViewsModel()
        await model.load { throw CancellationError() }
        XCTAssertFalse(model.loadFailed)
    }

    // MARK: Context menu marks

    private func item(played: Bool, favorite: Bool = false) throws -> BaseItemDto {
        let json = #"{"Id":"m1","Name":"Film","Type":"Movie","UserData":{"Played":\#(played),"IsFavorite":\#(favorite)}}"#
        return try JSONDecoder().decode(BaseItemDto.self, from: Data(json.utf8))
    }

    /// The card follows Mark as Watched at once, not at the next refresh.
    func testAnAcceptedMarkShowsOnTheCard() async throws {
        let overrides = ItemStateOverrides(notificationCenter: NotificationCenter())
        let film = try item(played: false)
        let accepted = await overrides.apply(.played(true), to: film.id) {}
        XCTAssertTrue(accepted)
        XCTAssertTrue(overrides.isPlayed(film))
        _ = await overrides.apply(.favorite(true), to: film.id) {}
        XCTAssertTrue(overrides.isFavorite(film))
    }

    /// A refused mark is reported (it was `try?`) and changes nothing.
    func testARefusedMarkChangesNothingAndSaysSo() async throws {
        let overrides = ItemStateOverrides(notificationCenter: NotificationCenter())
        let film = try item(played: true)
        let accepted = await overrides.apply(.played(false), to: film.id) { throw Unreachable() }
        XCTAssertFalse(accepted)
        XCTAssertTrue(overrides.isPlayed(film))
        XCTAssertFalse(ItemStateOverrides.Mark.played(false).failureMessage.isEmpty)
    }

    /// A mark made on a detail page shows on the cards too.
    func testAMarkMadeElsewhereShowsOnTheCard() throws {
        let center = NotificationCenter()
        let overrides = ItemStateOverrides(notificationCenter: center)
        center.post(name: .sashimiPlayedStateDidChange, object: PlayedStateChange(itemId: "m1", played: true))
        XCTAssertTrue(overrides.isPlayed(try item(played: false)))
    }
}
