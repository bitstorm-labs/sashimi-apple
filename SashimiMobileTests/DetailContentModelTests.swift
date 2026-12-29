import SwiftData
import XCTest
@testable import SashimiMobile

/// The logic `PhoneDetailView` and `MobileDetailView` each had their own copy
/// of (#1069), driven against a scripted server.
@MainActor
final class DetailContentModelTests: XCTestCase {
    private var online = true
    private let fake = FakeMediaServerClient(kind: .jellyfin)
    private var previousContainer: ModelContainer?

    override func setUp() async throws {
        try await super.setUp()
        previousContainer = DownloadManager.shared.modelContainer
    }

    override func tearDown() async throws {
        if let previousContainer { DownloadManager.shared.setModelContainer(previousContainer) }
        try await super.tearDown()
    }

    // MARK: - Loading

    /// An item from search has no overview or people: the page swaps in the
    /// full one, lists its season, and falls back on the show's ratings.
    func testAnEpisodeLoadsItsFullItemSeasonAndShow() async throws {
        let info = try JSONDecoder().decode(PlaybackInfoResponse.self, from: Data(#"{"MediaSources":[{"Id":"m1"}]}"#.utf8))
        let full = try item(#"{"Id":"e2","Name":"Two","Type":"Episode","SeriesId":"show","SeasonId":"s1","Overview":"All of it","RunTimeTicks":100,"UserData":{"PlaybackPositionTicks":50}}"#)
        let show = try item(#"{"Id":"show","Name":"Show","Type":"Series","CommunityRating":8.5,"CriticRating":91,"Status":"Continuing"}"#)
        let seasons = [try season("s1", 1), try season("s2", 2)]
        let episodes = [try episode("e1", season: "s1"), try episode("e2", season: "s1")]
        await fake.configure {
            $0.items = ["e2": full, "show": show]
            $0.seasons = seasons
            $0.episodesBySeason = ["s1": episodes]
            $0.playbackInfo = info
        }
        let model = try model(#"{"Id":"e2","Name":"Two","Type":"Episode","SeriesId":"show","SeasonId":"s1"}"#)

        await model.load()

        XCTAssertEqual(model.item.overview, "All of it")
        XCTAssertTrue(model.hasProgress)
        XCTAssertEqual(model.selectedSeason?.id, "s1")
        XCTAssertEqual(model.episodes.map(\.id), ["e1", "e2"])
        XCTAssertEqual(model.currentEpisodeId, "e2")
        XCTAssertEqual(model.communityRating, 8.5)
        XCTAssertEqual(model.criticRating, 91)
        XCTAssertEqual(model.seriesStatus, "Continuing")
        XCTAssertEqual(model.series?.id, "show")
        XCTAssertEqual(model.mediaInfo?.id, "m1")
        let calls = await fake.calls
        XCTAssertEqual(calls.filter { $0 == "getItem(show)" }.count, 1, "the show is asked for once")
    }

    /// Start Over beside Play from the start: arriving with the full item, it
    /// pushed the buttons after it along under a finger (#1166).
    func testAPageOpensWithItsRowsProgress() throws {
        let model = try model(#"{"Id":"m","Name":"M","Type":"Movie","RunTimeTicks":100,"UserData":{"PlaybackPositionTicks":50}}"#)
        XCTAssertTrue(model.hasProgress)
    }

    /// Play keeps its place while the next episode is looked for.
    func testASeriesOffersPlayWhileItLooksForTheEpisode() async throws {
        try await scriptSeries(nextUp: [])
        await fake.configure { $0.holds = ["getEpisodes(s1)"] }
        let model = try seriesModel()
        XCTAssertEqual(model.nextPlay, .finding)

        let load = Task { await model.load() }
        for _ in 0..<200 where !(await fake.isHolding("getEpisodes(s1)")) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.nextPlay, .finding)
        await fake.release("getEpisodes(s1)")
        await load.value
        XCTAssertEqual(model.nextEpisodeToPlay?.id, "a2")
    }

    func testPlayLooksAgainAfterAFailedLoad() async throws {
        try await scriptSeries(nextUp: [])
        await fake.configure { $0.error = FakeMediaServerClient.Failure() }
        let model = try seriesModel()
        await model.load()
        XCTAssertEqual(model.nextPlay, .failed)

        await fake.configure { $0.error = nil }
        await model.lookForNextEpisodeAgain()
        XCTAssertEqual(model.nextEpisodeToPlay?.id, "a2")
    }

    func testOfflineASeriesHasNoPlay() async throws {
        online = false
        let model = try seriesModel()
        await model.load()
        XCTAssertFalse(model.nextPlay.offersPlay)
    }

    func testASeriesOpensOnTheSeasonOfItsNextEpisode() async throws {
        let next = try episode("n", season: "s2")
        let other = try item(#"{"Id":"x","Name":"x","Type":"Episode","SeriesId":"another","SeasonId":"s9"}"#)
        try await scriptSeries(nextUp: [other, next])
        let model = try seriesModel()

        await model.load()

        XCTAssertEqual(model.nextEpisodeToPlay?.id, "n")
        XCTAssertEqual(model.selectedSeason?.id, "s2")
        XCTAssertEqual(model.episodes.map(\.id), ["b1"])
        XCTAssertFalse(model.isLoadingEpisodes)
        let calls = await fake.calls
        XCTAssertFalse(calls.contains { $0.hasPrefix("getPlaybackInfo") }, "a series has no file to describe")
    }

    /// A Siri deep-link to a season: that season, and Play inside it.
    func testAnAskedForSeasonWinsOverNextUp() async throws {
        try await scriptSeries(nextUp: [try episode("n", season: "s2")])
        let model = try seriesModel(initialSeasonID: "s1")

        await model.load()

        XCTAssertEqual(model.selectedSeason?.id, "s1")
        XCTAssertEqual(model.nextEpisodeToPlay?.id, "a2", "the first unwatched of the season asked for")
    }

    func testWithNothingInNextUpSpecialsComeLast() async throws {
        try await scriptSeries(nextUp: [])
        let model = try seriesModel()

        await model.load()

        XCTAssertEqual(model.nextEpisodeToPlay?.id, "a2")
        XCTAssertEqual(model.selectedSeason?.id, "s1")
    }

    /// Tap Season 1 then Season 2: Season 1's episodes land last and must not
    /// replace the ones on screen.
    func testALateSeasonDoesNotReplaceTheOneSelectedAfterIt() async throws {
        try await scriptSeries(nextUp: [])
        let model = try seriesModel()
        await model.load()
        await fake.configure { $0.holds = ["getEpisodes(s1)"] }

        let slow = model.select(try season("s1", 1))
        XCTAssertEqual(model.selectedSeason?.id, "s1", "selected at once")
        while !(await fake.isHolding("getEpisodes(s1)")) { try await Task.sleep(for: .milliseconds(10)) }
        await model.select(try season("s2", 2)).value
        await fake.release("getEpisodes(s1)")
        await slow.value

        XCTAssertEqual(model.selectedSeason?.id, "s2")
        XCTAssertEqual(model.episodes.map(\.id), ["b1"])
        XCTAssertFalse(model.isLoadingEpisodes)
    }

    /// The tabs are up while the page still looks for the next episode: a
    /// season tapped then must not be put back to the next episode's.
    func testASeasonTappedWhileTheSeriesLoadsIsKept() async throws {
        try await scriptSeries(nextUp: [])
        try await assertATapDuringLoadIsKept(try seriesModel())
    }

    /// An episode page listed its own season's episodes under the tapped tab.
    func testASeasonTappedWhileTheEpisodePageLoadsIsKept() async throws {
        try await scriptSeries(nextUp: [])
        try await assertATapDuringLoadIsKept(try model(#"{"Id":"a2","Name":"a2","Type":"Episode","SeriesId":"show","SeasonId":"s1"}"#))
    }

    /// Tap Season 2, leave before its episodes arrive, come back: the page
    /// loads again on its own season, and the spinner must not wait for the
    /// answer that is no longer wanted.
    func testAReloadEndsTheSpinnerOfASeasonItLeaves() async throws {
        try await scriptSeries(nextUp: [])
        let model = try model(#"{"Id":"a2","Name":"a2","Type":"Episode","SeriesId":"show","SeasonId":"s1"}"#)
        await model.load()
        await fake.configure { $0.holds = ["getEpisodes(s2)"] }
        let tap = model.select(try season("s2", 2))
        for _ in 0..<500 {
            if await fake.isHolding("getEpisodes(s2)") { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(model.isLoadingEpisodes)

        await model.load()
        XCTAssertFalse(model.isLoadingEpisodes)
        await fake.release("getEpisodes(s2)")
        await tap.value

        XCTAssertEqual(model.selectedSeason?.id, "s1")
        XCTAssertEqual(model.episodes.map(\.id), ["a1", "a2"])
        XCTAssertFalse(model.isLoadingEpisodes)
    }

    /// A reload that fails or is cancelled keeps the show and seasons it had.
    func testAFailedReloadKeepsTheShow() async throws {
        try await scriptSeries(nextUp: [])
        let model = try model(#"{"Id":"a2","Name":"a2","Type":"Episode","SeriesId":"show","SeasonId":"s1"}"#)
        await model.load()
        await fake.configure { $0.error = FakeMediaServerClient.Failure() }

        await model.load()

        XCTAssertEqual(model.series?.id, "show")
        XCTAssertEqual(model.seasons.count, 3)
        XCTAssertEqual(model.selectedSeason?.id, "s1")
        XCTAssertEqual(model.episodes.map(\.id), ["a1", "a2"])
    }

    /// The show's season list came back without the episode's season.
    func testAnEpisodeWhoseSeasonIsNotListedStillShowsItsSeason() async throws {
        let episodes = [try episode("q", season: "s9")]
        await fake.configure { $0.episodesBySeason = ["s9": episodes] }
        let model = try model(#"{"Id":"q","Name":"q","Type":"Episode","SeriesId":"show","SeasonId":"s9"}"#)

        await model.load()

        XCTAssertNil(model.selectedSeason)
        XCTAssertEqual(model.episodes.map(\.id), ["q"])
    }

    private func assertATapDuringLoadIsKept(_ model: DetailContentModel, line: UInt = #line) async throws {
        await fake.configure { $0.holds = ["getEpisodes(s1)"] }
        let load = Task { await model.load() }
        for _ in 0..<500 {
            if await fake.isHolding("getEpisodes(s1)") { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        await model.select(try season("s2", 2)).value
        await fake.release("getEpisodes(s1)")
        await load.value

        XCTAssertEqual(model.selectedSeason?.id, "s2", line: line)
        XCTAssertEqual(model.episodes.map(\.id), ["b1"], line: line)
        XCTAssertFalse(model.isLoadingEpisodes, line: line)
    }

    // MARK: - Offline

    func testOfflineASeriesListsItsDownloads() async throws {
        online = false
        try storeDownloads()
        let model = try seriesModel(serverID: "server")

        await model.load()

        XCTAssertEqual(model.seasons.map(\.indexNumber), [1, 2])
        XCTAssertEqual(model.episodes.map(\.id), ["d1"])
        let second = try XCTUnwrap(model.seasons.last)
        await model.select(second).value
        XCTAssertEqual(model.episodes.map(\.id), ["d2"])
        XCTAssertFalse(model.isLoadingEpisodes)
        let calls = await fake.calls
        XCTAssertEqual(calls, [], "nothing is asked of a server that can't be reached")
    }

    /// Online by the monitor, but the server doesn't answer.
    func testAFailedSeasonListFallsBackToTheDownloads() async throws {
        try storeDownloads()
        await fake.configure { $0.error = FakeMediaServerClient.Failure() }
        let model = try seriesModel(serverID: "server")

        await model.load()

        XCTAssertEqual(model.seasons.map(\.indexNumber), [1, 2])
        XCTAssertEqual(model.episodes.map(\.id), ["d1"])
    }

    // MARK: - Watched state

    func testTheWatchedToggleIsUndoneWhenTheServerRefuses() async throws {
        let movie = #"{"Id":"m","Name":"Movie","Type":"Movie","RunTimeTicks":100,"UserData":{"PlaybackPositionTicks":50}}"#
        let served = try item(movie)
        await fake.configure { $0.items = ["m": served] }
        let model = try model(movie)
        await model.load()

        await model.toggleWatched()
        XCTAssertTrue(model.isWatched)
        XCTAssertFalse(model.hasProgress)

        await fake.configure { $0.error = FakeMediaServerClient.Failure() }
        await model.toggleWatched()
        XCTAssertTrue(model.isWatched, "still watched on the server")
        let calls = await fake.calls
        XCTAssertEqual(calls.filter { $0.contains("mark") }.map { String($0) }, ["markPlayed(m)", "markUnplayed(m)"])
    }

    /// Not marked after all: Resume and Start Over come back with it.
    func testARefusedWatchedMarkKeepsTheSavedPosition() async throws {
        let movie = #"{"Id":"m","Name":"Movie","Type":"Movie","RunTimeTicks":100,"UserData":{"PlaybackPositionTicks":50}}"#
        let served = try item(movie)
        await fake.configure { $0.items = ["m": served] }
        let model = try model(movie)
        await model.load()
        await fake.configure { $0.error = FakeMediaServerClient.Failure() }

        await model.toggleWatched()

        XCTAssertFalse(model.isWatched)
        XCTAssertTrue(model.hasProgress)
    }

    // MARK: - Favorite

    /// The More menu's Favorite (#1008), and the cards' menus with it.
    func testFavoriteIsSentAndShownOnTheCardsToo() async throws {
        let id = "favorite-\(UUID().uuidString)"
        let model = try model(#"{"Id":"\#(id)","Name":"Movie","Type":"Movie"}"#)
        XCTAssertFalse(model.isFavorite)

        await model.toggleFavorite()
        XCTAssertTrue(model.isFavorite)
        XCTAssertTrue(ItemStateOverrides.shared.isFavorite(model.item))

        await model.toggleFavorite()
        XCTAssertFalse(model.isFavorite)
        XCTAssertFalse(ItemStateOverrides.shared.isFavorite(model.item))
        let calls = await fake.calls
        XCTAssertEqual(calls, ["markFavorite(\(id))", "removeFavorite(\(id))"])
        XCTAssertNil(model.errorMessage)
    }

    func testARefusedFavoriteIsTakenBackAndSaid() async throws {
        let id = "favorite-\(UUID().uuidString)"
        await fake.configure { $0.error = FakeMediaServerClient.Failure() }
        let model = try model(#"{"Id":"\#(id)","Name":"Movie","Type":"Movie"}"#)

        await model.toggleFavorite()

        XCTAssertFalse(model.isFavorite)
        XCTAssertFalse(ItemStateOverrides.shared.isFavorite(model.item))
        XCTAssertEqual(model.errorMessage, ItemStateOverrides.Mark.favorite(true).failureMessage)
    }

    func testASecondMarkWaitsForTheFirst() async throws {
        let id = "favorite-\(UUID().uuidString)"
        await fake.configure { $0.holds = ["markFavorite"] }
        let model = try model(#"{"Id":"\#(id)","Name":"Movie","Type":"Movie"}"#)
        let first = Task { await model.toggleFavorite() }
        for _ in 0..<500 where !(await fake.isHolding("markFavorite")) { try await Task.sleep(for: .milliseconds(10)) }
        let isHeld = await fake.isHolding("markFavorite")
        XCTAssertTrue(isHeld)
        XCTAssertTrue(model.isSendingFavorite)

        await model.toggleFavorite()
        XCTAssertTrue(model.isFavorite, "still the first one")
        await fake.release("markFavorite")
        await first.value

        XCTAssertFalse(model.isSendingFavorite)
        XCTAssertTrue(model.isFavorite)
        let calls = await fake.calls
        XCTAssertEqual(calls, ["markFavorite(\(id))"])
    }

    /// The row's copy is older than the server's answer.
    func testThePageTakesTheServersFavorite() async throws {
        let id = "favorite-\(UUID().uuidString)"
        let served = try item(#"{"Id":"\#(id)","Name":"Movie","Type":"Movie","UserData":{"IsFavorite":true}}"#)
        await fake.configure { $0.items = [id: served] }
        let model = try model(#"{"Id":"\#(id)","Name":"Movie","Type":"Movie","UserData":{"IsFavorite":false}}"#)
        await model.load()
        XCTAssertTrue(model.isFavorite)
    }

    /// Marked while the page was still loading: the answer asked for before
    /// the mark doesn't undo it.
    func testALoadAskedForBeforeTheMarkDoesNotUndoIt() async throws {
        let id = "favorite-\(UUID().uuidString)"
        let served = try item(#"{"Id":"\#(id)","Name":"Movie","Type":"Movie","UserData":{"IsFavorite":false}}"#)
        await fake.configure {
            $0.items = [id: served]
            $0.holds = ["getItem"]
        }
        let model = try model(#"{"Id":"\#(id)","Name":"Movie","Type":"Movie"}"#)
        let load = Task { await model.load() }
        for _ in 0..<500 where !(await fake.isHolding("getItem")) { try await Task.sleep(for: .milliseconds(10)) }
        let isHeld = await fake.isHolding("getItem")
        XCTAssertTrue(isHeld, "the load is still on its way")

        await model.toggleFavorite()
        await fake.release("getItem")
        await load.value

        XCTAssertTrue(model.isFavorite)
    }

    // MARK: - Season marks

    /// A season mark goes to the page's own server, not the active one, and
    /// the page stays on its season.
    func testASeasonMarkGoesToThePagesServerAndKeepsTheSeason() async throws {
        try await scriptSeries(nextUp: [])
        let model = try seriesModel()
        await model.load()
        let second = try season("s2", 2)
        await model.select(second).value
        XCTAssertEqual(model.seasonWatchAction(for: second), .markWatched)
        let watched = try episode("b1", season: "s2", played: true)
        await fake.configure { $0.episodesBySeason["s2"] = [watched] }

        await model.applySeasonWatch(SeasonWatchRequest(season: second, action: .markWatched))

        let calls = await fake.calls
        XCTAssertTrue(calls.contains("markPlayed(s2)"))
        XCTAssertEqual(model.selectedSeason?.id, "s2")
        XCTAssertEqual(model.seasonWatchAction(for: second), .markUnwatched)
        XCTAssertNil(model.errorMessage)
    }

    func testARefusedSeasonMarkSaysSo() async throws {
        await fake.configure { $0.error = FakeMediaServerClient.Failure() }
        let model = try seriesModel()

        await model.applySeasonWatch(SeasonWatchRequest(season: try season("s1", 1), action: .markWatched))

        XCTAssertEqual(model.errorMessage, SeasonWatchAction.failureMessage)
    }

    /// Marked on the episode page over this one (#750).
    func testAMarkMadeElsewhereShowsOnTheEpisodes() async throws {
        try await scriptSeries(nextUp: [])
        let model = try seriesModel()
        await model.load()
        let watched = [try episode("a1", season: "s1", played: true), try episode("a2", season: "s1", played: true)]
        await fake.configure { $0.episodesBySeason["s1"] = watched }

        await model.applyPlayedStateChange(PlayedStateChange(itemId: "a2", played: true))

        XCTAssertEqual(model.episodes.map { $0.userData?.played }, [true, true])
        XCTAssertFalse(model.isWatched, "an episode's mark is not the series'")
    }

    func testAfterPlaybackTheSeriesMovesOn() async throws {
        try await scriptSeries(nextUp: [try episode("a2", season: "s1")])
        let model = try seriesModel()
        await model.load()
        let next = try episode("b1", season: "s2")
        await fake.configure { $0.nextUp = [next] }

        await model.refreshPlaybackState()

        XCTAssertEqual(model.nextEpisodeToPlay?.id, "b1")
        XCTAssertEqual(model.selectedSeason?.id, "s1", "the season on screen stays")
    }

    // MARK: - Actions

    /// The iPad copy fell back to the item's own id here, which has no
    /// episodes under it; the iPhone's used the show it belongs to.
    func testShuffleUsesTheShowTheItemBelongsTo() async throws {
        let picked = try episode("r", season: "s1")
        await fake.configure { $0.randomItem = picked }
        let series = await (try seriesModel()).randomEpisodeToPlay()
        let child = await (try model(#"{"Id":"e","Name":"e","Type":"Episode","ParentId":"parent"}"#)).randomEpisodeToPlay()

        XCTAssertEqual([series?.id, child?.id], ["r", "r"])
        let calls = await fake.calls
        XCTAssertEqual(calls, ["getRandomItem(parentId:show itemTypes:[Episode])", "getRandomItem(parentId:parent itemTypes:[Episode])"])
    }

    /// Play pressed before its episode is known, then something else: only
    /// that may start (#1166).
    func testShuffleAndTrailerEndTheWaitOfAnEarlyPlay() async throws {
        let model = try seriesModel()
        XCTAssertEqual(model.playPress.press(model.nextPlay), .wait)
        _ = await model.randomEpisodeToPlay()
        XCTAssertFalse(model.playPress.isWaiting)
        XCTAssertEqual(model.playPress.press(model.nextPlay), .wait)
        _ = await model.trailerToPlay()
        XCTAssertFalse(model.playPress.isWaiting)
    }

    /// More opened before the page had fetched its series.
    func testGoToSeriesFetchesTheSeriesOnce() async throws {
        let show = try item(#"{"Id":"show","Name":"Show","Type":"Series"}"#)
        await fake.configure { $0.items = ["show": show] }
        let model = try model(#"{"Id":"e","Name":"e","Type":"Episode","SeriesId":"show"}"#)

        let first = await model.loadedSeries(id: "show")
        let second = await model.loadedSeries(id: "show")

        XCTAssertEqual([first?.id, second?.id], ["show", "show"])
        let calls = await fake.calls
        XCTAssertEqual(calls, ["getItem(show)"])
    }

    /// Refresh and Delete go through the active server's client: never offered
    /// or sent for a page on another server.
    func testAdminActionsAreRefusedForAnotherServersItem() async throws {
        let model = try model(#"{"Id":"m","Name":"Movie","Type":"Movie","CanDelete":true}"#, serverID: "not-the-active-server")

        let deleted = await model.deleteItem()
        await model.refreshMetadata()

        XCTAssertFalse(deleted)
        XCTAssertNil(model.errorMessage, "refused before any request")
        XCTAssertFalse(model.isRefreshing)
    }

    // MARK: - Pictures

    /// The iPad's channel art fell back to the active server's address; every
    /// other picture on both pages shows nothing instead.
    func testAServerNoLongerSavedHasNoPictures() throws {
        let model = try model(#"{"Id":"m","Name":"Movie","Type":"Movie"}"#, serverID: "gone")
        XCTAssertNil(model.imageURL("m", "Primary", maxWidth: 160))
        XCTAssertNil(model.heroURL(maxWidth: 1000, isYouTube: false))
    }

    /// Only the full item tells: lists leave the logo out of what they ask for.
    func testAnItemKnownToHaveNoLogoIsNotAskedForOne() async throws {
        let plain = #"{"Id":"m","Name":"Movie","Type":"Movie","ImageTags":{"Primary":"p"}}"#
        let withLogo = try item(#"{"Id":"m","Name":"Movie","Type":"Movie","ImageTags":{"Logo":"l"}}"#)
        let model = try model(plain)
        XCTAssertNotNil(model.logoURL(for: "m"), "a list's item doesn't say")

        await fake.configure { $0.items = ["m": withLogo] }
        await model.load()
        XCTAssertNotNil(model.logoURL(for: "m"))

        let served = try item(plain)
        await fake.configure { $0.items = ["m": served] }
        await model.load()
        XCTAssertNil(model.logoURL(for: "m"))
    }

    func testTheIPhoneAsksForAChannelBannerWiderThanItsFrame() {
        XCTAssertEqual(DetailContentModel.phoneHeroWidth(points: 0, isBanner: true), 1920)
        XCTAssertEqual(DetailContentModel.phoneHeroWidth(points: 400, isBanner: false), ImageSizing.backdropPixelWidth(points: 400))
        XCTAssertEqual(DetailContentModel.phoneHeroWidth(points: 0, isBanner: false), ImageSizing.backdropPixelWidth(points: 440))
    }

    func testABannerIsNeverAskedForSmallerThan1920() {
        XCTAssertEqual([750, 2600].map { DetailContentModel.heroRequestWidth($0, isBanner: true) }, [1920, 2600])
        XCTAssertEqual(DetailContentModel.heroRequestWidth(750, isBanner: false), 750)
    }

    func testYouTubeIsRecognisedByLibraryNameOrPath() throws {
        let plain = try item(#"{"Id":"a","Name":"a","Type":"Series"}"#)
        let byPath = try item(#"{"Id":"b","Name":"b","Type":"Series","Path":"/media/YouTube/b"}"#)
        XCTAssertTrue(DetailContentModel.isYouTube(plain, libraryName: "My YouTube"))
        XCTAssertFalse(DetailContentModel.isYouTube(plain, libraryName: "Shows"))
        XCTAssertFalse(DetailContentModel.isYouTube(plain, libraryName: nil))
        XCTAssertTrue(DetailContentModel.isYouTube(byPath, libraryName: "Shows"))
    }

    // MARK: - Wording

    /// The iPad said "DD+" where the iPhone and Apple TV say "Dolby Digital+".
    func testCodecNames() {
        XCTAssertEqual(
            ["ac3", "eac3", "truehd", "h265", "avc", "dts", "opus"].map(DetailText.codec),
            ["Dolby Digital", "Dolby Digital+", "Dolby TrueHD", "HEVC", "H.264", "DTS", "OPUS"]
        )
        XCTAssertEqual(["eac3", "dca", "aac"].map(DetailText.audioLogoName), ["DolbyDigitalPlus", "DTS", nil])
        XCTAssertEqual([6, 8, 4].map(DetailText.channels), ["5.1", "7.1", "4ch"])
    }

    func testAnOverviewLosesItsLinks() {
        XCTAssertEqual(DetailText.strippingURLs(" Watch https://host.example/a?b=1 now\nhttp://host.example "), "Watch now")
        XCTAssertEqual(DetailText.strippingURLs("https://host.example"), "")
    }

    func testEndsAtCountsFromTheSavedPosition() throws {
        let hour = 36_000_000_000
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let half = try item(#"{"Id":"m","Name":"m","Type":"Movie","RunTimeTicks":\#(hour * 2),"UserData":{"PlaybackPositionTicks":\#(hour)}}"#)
        let done = try item(#"{"Id":"m","Name":"m","Type":"Movie","RunTimeTicks":\#(hour),"UserData":{"PlaybackPositionTicks":\#(hour)}}"#)
        let expected = ClockTime.time(now.addingTimeInterval(3600))
        XCTAssertEqual(DetailText.endsAt(half, now: now)?.contains(expected), true)
        XCTAssertNil(DetailText.endsAt(done, now: now))
    }

    /// As on Apple TV: on an episode's page the list is of the others.
    func testAnEpisodesPageHeadsItsListMoreEpisodes() throws {
        XCTAssertEqual(try model(#"{"Id":"e2","Name":"Two","Type":"Episode","SeriesId":"show"}"#).episodesHeading, "More Episodes")
        XCTAssertEqual(try seriesModel().episodesHeading, "Episodes")
    }

    // MARK: - Helpers

    private func item(_ json: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(json.utf8))
    }

    private func season(_ id: String, _ number: Int) throws -> BaseItemDto {
        try item(#"{"Id":"\#(id)","Name":"Season \#(number)","Type":"Season","SeriesId":"show","IndexNumber":\#(number)}"#)
    }

    private func episode(_ id: String, season: String, played: Bool = false) throws -> BaseItemDto {
        try item(#"{"Id":"\#(id)","Name":"\#(id)","Type":"Episode","SeriesId":"show","SeasonId":"\#(season)","UserData":{"Played":\#(played)}}"#)
    }

    private func model(_ json: String, serverID: String? = nil, initialSeasonID: String? = nil) throws -> DetailContentModel {
        DetailContentModel(
            item: try item(json), serverID: serverID, initialSeasonID: initialSeasonID,
            client: fake, isOnline: { [unowned self] in self.online }
        )
    }

    private func seriesModel(serverID: String? = nil, initialSeasonID: String? = nil) throws -> DetailContentModel {
        try model(#"{"Id":"show","Name":"Show","Type":"Series"}"#, serverID: serverID, initialSeasonID: initialSeasonID)
    }

    /// Specials first, as Jellyfin lists them; Season 1 half watched.
    private func scriptSeries(nextUp: [BaseItemDto]) async throws {
        let show = try item(#"{"Id":"show","Name":"Show","Type":"Series"}"#)
        let seasons = [try season("s0", 0), try season("s1", 1), try season("s2", 2)]
        let episodes = [
            "s0": [try episode("z1", season: "s0")],
            "s1": [try episode("a1", season: "s1", played: true), try episode("a2", season: "s1")],
            "s2": [try episode("b1", season: "s2")]
        ]
        await fake.configure {
            $0.items = ["show": show]
            $0.seasons = seasons
            $0.episodesBySeason = episodes
            $0.nextUp = nextUp
        }
    }

    /// A finished episode in each of two seasons, plus ones that don't belong:
    /// still downloading, another show, another server.
    private func storeDownloads() throws {
        let container = try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        DownloadManager.shared.setModelContainer(container)
        func store(_ id: String, season: Int, series: String = "show", server: String = "server", status: DownloadStatus = .completed) {
            let record = DownloadedItem(
                itemId: id, name: id, itemType: .episode, quality: .high,
                serverID: server, seasonNumber: season, episodeNumber: 1, seriesId: series
            )
            record.status = status
            container.mainContext.insert(record)
        }
        store("d2", season: 2)
        store("d1", season: 1)
        store("pending", season: 1, status: .queued)
        store("other-show", season: 1, series: "another")
        store("other-server", season: 1, server: "elsewhere")
        try container.mainContext.save()
    }
}
