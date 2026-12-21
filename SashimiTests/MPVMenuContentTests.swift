import XCTest
@testable import Sashimi

/// The mpv top row's menus: the same options as the Apple player's menus,
/// plus "Original" quality, with ✓ on what is in force.
@MainActor
final class MPVMenuContentTests: XCTestCase {
    private var engine: FakePlaybackEngine!
    private var vm: PlayerViewModel!
    private var store: VideoViewModeStore!
    private var defaultsSuite: String!

    override func setUp() async throws {
        engine = FakePlaybackEngine(kind: .mpv)
        vm = PlayerViewModel(client: JellyfinClient(), reporter: ChannelPlaybackReporter())
        vm.engine = engine
        defaultsSuite = "MPVMenuContentTests-\(UUID().uuidString)"
        store = VideoViewModeStore(defaults: try XCTUnwrap(UserDefaults(suiteName: defaultsSuite)))
    }

    override func tearDown() async throws {
        UserDefaults().removePersistentDomain(forName: defaultsSuite)
    }

    func testQualityRowsOnMPVStartWithOriginalAndKeepTodaysTiers() {
        XCTAssertEqual(MPVMenuContent.rows(for: .quality, viewModel: vm, viewModes: store).map(\.id),
                       ["original", "auto", "4k-120m", "4k-80m", "4k-40m", "4k-20m", "1080", "720", "720-2m", "480-1m", "360"])
    }

    func testAppleMenuTiersAreUnchanged() {
        XCTAssertEqual(QualityOption.standardTiers, [
            .auto, .quality4K120, .quality4K80, .quality4K40, .quality4K20, .quality1080p, .quality720p
        ])
        XCTAssertFalse(QualityOption.lowBandwidthTiers.contains(.original))
    }

    func testOriginalHasNoCap() {
        XCTAssertNil(QualityOption.original.maxBitrate)
        XCTAssertNil(QualityOption.original.maxWidth)
        XCTAssertEqual(QualityOption.original.menuTitle, "Original")
        XCTAssertEqual(QualityOption.mpvTiers, [
            .original, .auto, .quality4K120, .quality4K80, .quality4K40, .quality4K20, .quality1080p, .quality720p
        ])
        // Never a step-down target: it is no cap at all.
        XCTAssertNotEqual(QualityOption.steppedDown(fromBitrate: 100_000_000), .original)
    }

    func testQualityRowTicksTheSelectedTier() {
        vm.selectedQuality = .original
        let rows = MPVMenuContent.rows(for: .quality, viewModel: vm, viewModes: store)
        XCTAssertEqual(rows.filter(\.isSelected).map(\.id), ["original"])
    }

    func testSpeedRowsMatchTodaysMenu() {
        engine.rate = 1.5
        let rows = MPVMenuContent.rows(for: .speed, viewModel: vm, viewModes: store)
        XCTAssertEqual(rows.map(\.id), ["0.5", "0.75", "1", "1.25", "1.5", "2"])
        XCTAssertEqual(rows.map(\.isSelected), [false, false, false, false, true, false])
        XCTAssertEqual(vm.playbackSpeed, 1.5)
    }

    func testSpeedRowSetsTheEngineRate() async throws {
        let row = try XCTUnwrap(MPVMenuContent.rows(for: .speed, viewModel: vm, viewModes: store).first { $0.id == "0.75" })
        await MPVMenuContent.choose(row, in: .speed, viewModel: vm, viewModes: store)
        XCTAssertEqual(engine.rate, 0.75)
    }

    func testZoomRowAppliesToEngine() async throws {
        let rows = MPVMenuContent.rows(for: .zoom, viewModel: vm, viewModes: store)
        XCTAssertEqual(rows.map(\.id), ["normal", "zoom", "stretch", "use-for-all"])
        let zoom = try XCTUnwrap(rows.first { $0.id == "zoom" })
        await MPVMenuContent.choose(zoom, in: .zoom, viewModel: vm, viewModes: store)
        XCTAssertEqual(engine.viewModes, [.zoom])
        XCTAssertEqual(store.activeMode, .zoom)
        let ticked = MPVMenuContent.rows(for: .zoom, viewModel: vm, viewModes: store).filter(\.isSelected).map(\.id)
        XCTAssertEqual(ticked, ["zoom"])
    }

    func testUseForAllSavesTheActiveModeAsDefault() async throws {
        store.choose(.stretch)
        let rows = MPVMenuContent.rows(for: .zoom, viewModel: vm, viewModes: store)
        let useForAll = try XCTUnwrap(rows.last)
        XCTAssertFalse(useForAll.isSelected)
        await MPVMenuContent.choose(useForAll, in: .zoom, viewModel: vm, viewModes: store)
        XCTAssertEqual(store.defaultMode, .stretch)
        XCTAssertEqual(MPVMenuContent.rows(for: .zoom, viewModel: vm, viewModes: store).last?.isSelected, true)
    }

    func testEpisodesRowsTickTheCurrentEpisode() async {
        let episodes = (1...3).map { Self.episode(index: $0) }
        vm = PlayerViewModel(
            client: JellyfinClient(),
            navigationClient: SeasonNavigationClient(itemsByParent: ["season-1": episodes]),
            reporter: ChannelPlaybackReporter()
        )
        vm.currentItem = episodes[1]
        await vm.loadSeasonEpisodes()
        let rows = MPVMenuContent.rows(for: .episodes, viewModel: vm, viewModes: store)
        XCTAssertEqual(rows.map(\.id), ["episode-1", "episode-2", "episode-3"])
        XCTAssertEqual(rows.map(\.isSelected), [false, true, false])
    }

    func testPickingAnotherEpisodeTransitionsToIt() async throws {
        let episodes = (1...3).map { Self.episode(index: $0) }
        let loader = RecordingLoader()
        vm = PlayerViewModel(
            client: JellyfinClient(),
            navigationClient: SeasonNavigationClient(itemsByParent: ["season-1": episodes]),
            reporter: ChannelPlaybackReporter(),
            transitionLoader: loader
        )
        vm.currentItem = episodes[1]
        await vm.loadSeasonEpisodes()
        let rows = MPVMenuContent.rows(for: .episodes, viewModel: vm, viewModes: store)

        await MPVMenuContent.choose(rows[1], in: .episodes, viewModel: vm, viewModes: store)
        XCTAssertEqual(loader.loaded, [], "the playing episode does nothing")
        await MPVMenuContent.choose(rows[2], in: .episodes, viewModel: vm, viewModes: store)
        XCTAssertEqual(loader.loaded, ["episode-3"])
    }

    /// Like a view-mode pick, a speed picked on mpv carries to the next
    /// engine (a rebuilt stream, a retry, the next episode).
    func testPickedSpeedCarriesToTheNextEngine() throws {
        vm.setPlaybackSpeed(1.25)
        let next = FakePlaybackEngine(kind: .mpv)
        vm.startEngine(next, url: try XCTUnwrap(URL(string: "https://example.invalid/v.mkv")), headers: [:],
                       generation: PlayerViewModel.PlaybackGeneration(itemID: "x", attempt: vm.playbackAttempt))
        XCTAssertEqual(next.rate, 1.25)
        XCTAssertEqual(vm.playbackSpeed, 1.25)
    }

    func testEpisodesTabOnlyForEpisodesOutsideStations() {
        vm.currentItem = Self.episode(index: 1)
        XCTAssertTrue(MPVMenuContent.tabs(viewModel: vm).contains(.episodes))
        vm.currentItem = Self.episode(index: 1, type: .movie)
        XCTAssertFalse(MPVMenuContent.tabs(viewModel: vm).contains(.episodes))
    }

    func testAudioRowsUseMenuLabelsAndTickTheSelection() {
        vm.audioTracks = [
            AudioTrackOption(id: "a1", displayName: "English", languageCode: "eng", index: 1,
                             menuLabel: "English · TrueHD 7.1 Atmos"),
            AudioTrackOption(id: "a2", displayName: "English", languageCode: "eng", index: 2,
                             menuLabel: "English · AC-3 5.1")
        ]
        vm.selectedAudioTrackId = "a1"
        let rows = MPVMenuContent.rows(for: .audio, viewModel: vm, viewModes: store)
        XCTAssertEqual(rows.map(\.title), ["English · TrueHD 7.1 Atmos", "English · AC-3 5.1"])
        XCTAssertEqual(rows.map(\.isSelected), [true, false])
    }

    func testMPVViewModeMapsToMPVProperties() {
        XCTAssertEqual(MPVViewModeOptions.properties(for: .normal).map { "\($0.0)=\($0.1)" }, ["panscan=0", "keepaspect=yes"])
        XCTAssertEqual(MPVViewModeOptions.properties(for: .zoom).map { "\($0.0)=\($0.1)" }, ["panscan=1", "keepaspect=yes"])
        XCTAssertEqual(MPVViewModeOptions.properties(for: .stretch).map { "\($0.0)=\($0.1)" }, ["panscan=0", "keepaspect=no"])
    }

    private static func episode(index: Int, type: ItemType = .episode) -> BaseItemDto {
        BaseItemDto(
            id: "episode-\(index)", name: "Episode \(index)", type: type,
            seriesName: "Show", seriesId: "series-1", seasonId: "season-1", parentId: "season-1",
            indexNumber: index, parentIndexNumber: 1, overview: nil,
            runTimeTicks: nil, userData: nil, imageTags: nil,
            backdropImageTags: nil, parentBackdropImageTags: nil,
            primaryImageAspectRatio: nil, mediaType: nil, libraryName: nil, productionYear: nil,
            communityRating: nil, officialRating: nil, genres: nil,
            taglines: nil, people: nil, criticRating: nil,
            premiereDate: nil, chapters: nil, path: nil, remoteTrailers: nil, localTrailerCount: nil, mediaStreams: nil
        )
    }
}

@MainActor
private final class RecordingLoader: PlayerTransitionLoader {
    private(set) var loaded: [String] = []
    func load(item: BaseItemDto, startFromBeginning: Bool) async { loaded.append(item.id) }
}

private actor SeasonNavigationClient: PlayerEpisodeNavigationClient {
    let itemsByParent: [String: [BaseItemDto]]

    init(itemsByParent: [String: [BaseItemDto]]) {
        self.itemsByParent = itemsByParent
    }

    func getPlayerItems(parentId: String, includeTypes: [ItemType], sortBy: String, limit: Int) async throws -> ItemsResponse {
        let items = itemsByParent[parentId] ?? []
        return ItemsResponse(items: items, totalRecordCount: items.count)
    }
}
