import XCTest
import AVFoundation
@testable import Sashimi

/// Task 14: the services a Plex server reaches go through
/// `SessionManager.currentClient` / `makeMediaClient(for:)`. With Jellyfin
/// active those are `JellyfinClient.shared` and the scoped `JellyfinClient`,
/// so the Jellyfin path makes the same calls on the same objects; with Plex
/// active they are that server's `PlexClient`.
@MainActor
final class SeamCallSiteTests: XCTestCase {
    private let defaultsKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName",
                                "legacyAccessTokenServerID", "activeServerKind"]
    private var savedDefaults: [String: Any] = [:]
    private var savedLegacyToken: String?
    private var keychainToClean: Set<String> = []
    private let suite = "SeamCallSiteTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard
    private let journalDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SeamCallSiteTests-\(UUID().uuidString)", isDirectory: true)
    private let plexURL = "https://plex.example:32400"
    private let movie = "47673"
    private let episode = "47783"

    override func setUp() async throws {
        try await super.setUp()
        for key in defaultsKeys {
            if let value = UserDefaults.standard.object(forKey: key) { savedDefaults[key] = value }
            UserDefaults.standard.removeObject(forKey: key)
        }
        savedLegacyToken = KeychainHelper.get(forKey: "accessToken")
        _ = KeychainHelper.delete(forKey: "accessToken")
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
        JellyfinRouteStub.routes["GET /Playback/BitrateTest"] = (200, String(repeating: "0", count: 1_100_000))
    }

    override func tearDown() async throws {
        await JellyfinClient.shared.clearCredentials()
        for key in keychainToClean { _ = KeychainHelper.delete(forKey: key) }
        keychainToClean = []
        for key in defaultsKeys {
            if let value = savedDefaults[key] {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        savedDefaults = [:]
        if let savedLegacyToken {
            _ = KeychainHelper.save(savedLegacyToken, forKey: "accessToken")
        } else {
            _ = KeychainHelper.delete(forKey: "accessToken")
        }
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: journalDirectory)
        JellyfinClient.testURLProtocolClasses = []
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        try await super.tearDown()
    }

    // MARK: - Helpers

    private func url(_ string: String) throws -> URL { try XCTUnwrap(URL(string: string)) }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func item(_ id: String, type: String = "Movie", seriesId: String? = nil) throws -> BaseItemDto {
        let series = seriesId.map { #","SeriesId":"\#($0)""# } ?? ""
        return try decode(BaseItemDto.self, #"{"Id":"\#(id)","Name":"\#(id)","Type":"\#(type)"\#(series)}"#)
    }

    private func saveToken(_ token: String, forKey key: String) {
        XCTAssertTrue(KeychainHelper.save(token, forKey: key))
        keychainToClean.insert(key)
    }

    /// A manager whose active server is one Plex server (its connection
    /// probe always answers), with the server's client journaling into a
    /// temporary directory.
    private func plexSession(id: String = "plex-a") async throws -> (manager: SessionManager, server: ServerConfig) {
        let address = try url(plexURL)
        let server = ServerConfig(
            id: id, name: "Home", url: address, username: "owner", userId: "account-uuid", kind: .plex,
            plex: PlexServerInfo(
                machineIdentifier: "machine-\(id)", accountUUID: "account-uuid", isOwned: true, sourceTitle: nil,
                connections: [PlexConnectionInfo(uri: address, isLocal: true, isRelay: false)], lastGoodURI: address
            )
        )
        saveToken("plex-server-token", forKey: "accessToken.\(id)")
        let manager = SessionManager(
            restoreOnLaunch: false, initialServers: [server], initialActiveServerId: nil, initialDefaultServerId: id
        )
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { _ in true }
        await manager.switchServer(to: id)
        let client = try XCTUnwrap(manager.currentClient as? PlexClient)
        #if DEBUG
        await client.setProgressJournal(PlexProgressJournal(directory: journalDirectory))
        #endif
        return (manager, server)
    }

    private func routeMetadata() throws {
        for (id, fixture) in [(movie, "metadata-movie"), (episode, "metadata-episode-dv")] {
            JellyfinRouteStub.routes["GET /library/metadata/\(id)"] =
                (200, try XCTUnwrap(String(bytes: PlexFixture.load(fixture), encoding: .utf8)))
        }
    }

    private func stubbedSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [JellyfinRouteStub.self]
        return URLSession(configuration: config)
    }

    // MARK: - Home

    func testHomeViewModelLoadsFromAnyMediaLibraryClient() async throws {
        let fake = FakeMediaServerClient(kind: .plex, serverURL: try url(plexURL), userId: "account-uuid")
        let library = try decode(JellyfinLibrary.self, #"{"Id":"1","Name":"Movies","CollectionType":"movies"}"#)
        let onDeck = try item("e1", type: "Episode", seriesId: "s1")
        let resume = try item("m1")
        let latest = try item("m2")
        await fake.configure {
            $0.libraryViews = [library]
            $0.continueWatching = nil
            $0.nextUp = [onDeck]
            $0.resumeItems = [resume]
            $0.latestMedia = [latest]
        }
        let viewModel = HomeViewModel(client: fake, hideStore: ContinueWatchingHideStore(defaults: defaults))

        await viewModel.loadContent()

        XCTAssertNil(viewModel.error)
        XCTAssertEqual(Set(viewModel.continueWatchingItems.map(\.id)), ["e1", "m1"], "row built locally from resume + on deck")
        XCTAssertEqual(viewModel.libraries.map(\.id), ["1"])
        XCTAssertEqual(viewModel.heroItems.map(\.id), ["m2"])
        let calls = await fake.calls
        XCTAssertTrue(calls.contains("getContinueWatching(limit:20)"))
        XCTAssertTrue(calls.contains("getResumeItems(limit:20)"))
        XCTAssertTrue(calls.contains("getNextUp(seriesId:nil limit:50)"))
        XCTAssertTrue(calls.contains("getLatestMedia(parentId:1 limit:10 includeWatched:false collectionType:nil groupItems:false)"))
    }

    /// Ruling F7: a live Home (a `@StateObject`) follows a server switch.
    func testHomeViewModelFollowsTheActiveServer() async throws {
        let first = FakeMediaServerClient(kind: .jellyfin)
        let second = FakeMediaServerClient(kind: .plex)
        let libraryA = try decode(JellyfinLibrary.self, #"{"Id":"a","Name":"A"}"#)
        let libraryB = try decode(JellyfinLibrary.self, #"{"Id":"b","Name":"B"}"#)
        await first.configure { $0.libraryViews = [libraryA] }
        await second.configure { $0.libraryViews = [libraryB] }
        var active: any MediaLibraryClient = first
        let viewModel = HomeViewModel(clientProvider: { active }, hideStore: ContinueWatchingHideStore(defaults: defaults))

        await viewModel.loadContent()
        XCTAssertEqual(viewModel.libraries.map(\.id), ["a"])
        active = second
        await viewModel.loadContent()
        XCTAssertEqual(viewModel.libraries.map(\.id), ["b"])
        let secondCalls = await second.calls
        XCTAssertTrue(secondCalls.contains("getLibraryViews"))
    }

    /// Ruling F18: hidden Continue Watching entries on Plex are scoped by the
    /// saved server, not by a connection URL a re-resolve can change.
    func testPlexHideScopeUsesServerIdNotConnectionURL() async throws {
        func plex(_ serverID: String, _ address: String) throws -> PlexClient {
            PlexClient(
                serverID: serverID, baseURL: try url(address), token: "t", accountUUID: "account-uuid",
                machineIdentifier: "m-\(serverID)"
            )
        }
        let local = await ContinueWatchingHideStore.scope(for: try plex("plex-a", "https://192-0-2-2.abc.plex.example:32400"))
        let relay = await ContinueWatchingHideStore.scope(for: try plex("plex-a", "https://relay.plex.example:8443"))
        let other = await ContinueWatchingHideStore.scope(for: try plex("plex-b", "https://192-0-2-2.abc.plex.example:32400"))
        XCTAssertEqual(local, "plex:plex-a|account-uuid")
        XCTAssertEqual(local, relay)
        XCTAssertNotEqual(local, other)

        let jellyfinURL = try url("https://jf.example:8920")
        let jellyfin = JellyfinClient(serverURL: jellyfinURL, accessToken: "t", userId: "user-1")
        let jellyfinScope = await ContinueWatchingHideStore.scope(for: jellyfin)
        XCTAssertEqual(jellyfinScope, ContinueWatchingHideStore.scope(serverURL: jellyfinURL, userId: "user-1"), "Jellyfin unchanged")
    }

    // MARK: - Player

    func testPlayerViewModelUsesInjectedPlexClient() async throws {
        try XCTSkipIf(PlaybackSettings.shared.maxBitrate != 0, "Settings cap set on this host")
        let fake = FakeMediaServerClient(kind: .plex)
        let viewModel = PlayerViewModel(client: fake)
        XCTAssertTrue((viewModel.client as AnyObject) === fake)
        XCTAssertNil(viewModel.jellyfinClient, "no Stations calls on Plex")

        try? await viewModel.setupPlayer(for: try item(movie))
        let card = await viewModel.upNextCard(for: try item(movie), channelID: "c", startsAt: Date())

        XCTAssertNil(card.logoURL)
        let calls = await fake.calls
        XCTAssertEqual(calls.filter { $0.hasPrefix("getPlaybackInfo(itemId:\(movie) ") }.count, 1)
    }

    private func transcodingInfo() throws -> PlaybackInfoResponse {
        try decode(PlaybackInfoResponse.self, """
        {"PlaySessionId":"ps","MediaSources":[{"Id":"p1","TranscodingUrl":"/video/:/transcode/universal/start.m3u8",
          "Bitrate":80000000,"SupportsTranscoding":true,
          "MediaStreams":[{"Type":"Video","Index":0,"Width":3840,"Height":2160}]}]}
        """)
    }

    private func playerCalls(capabilities: ServerCapabilities) async throws -> (PlayerViewModel, [String]) {
        let fake = FakeMediaServerClient(kind: capabilities.adaptiveQuality ? .jellyfin : .plex, capabilities: capabilities)
        let info = try transcodingInfo()
        await fake.configure {
            $0.playbackInfo = info
            $0.bandwidth = JellyfinClient.BandwidthStatus(measuredBitrate: 4_000_000, cap: 4_000_000, isLocalServer: false, isWired: false)
        }
        let viewModel = PlayerViewModel(client: fake)
        viewModel.selectedQuality = .auto
        try? await viewModel.setupPlayer(for: try item(movie))
        return (viewModel, await fake.calls)
    }

    /// Ruling F8: Auto on Plex sends no cap, retries nothing and never
    /// renegotiates; Plex's decision call decides.
    func testPlexPlaybackAutoQualitySendsNoCap() async throws {
        try XCTSkipIf(PlaybackSettings.shared.maxBitrate != 0, "Settings cap set on this host")
        try XCTSkipIf(PlaybackSettings.shared.forceDirectPlay, "Force Direct Play set on this host")

        // Control: the same answer on Jellyfin takes the constrained-Auto retry.
        let (_, jellyfinCalls) = try await playerCalls(capabilities: .jellyfin)
        XCTAssertTrue(
            jellyfinCalls.contains { $0.hasPrefix("getPlaybackInfo(") && !$0.contains("maxBitrate:nil") },
            "Jellyfin re-requests a lighter, capped stream"
        )

        let (viewModel, calls) = try await playerCalls(capabilities: .plex)
        let infoCalls = calls.filter { $0.hasPrefix("getPlaybackInfo(") }
        XCTAssertFalse(infoCalls.isEmpty)
        // (A second, identical request is the track-resolution pass, which
        // runs on any server.)
        XCTAssertTrue(infoCalls.allSatisfy { $0.contains("maxBitrate:nil maxWidth:nil") }, "no capped re-request: \(infoCalls)")
        XCTAssertFalse(calls.contains("waitForBandwidthMeasurement"))
        XCTAssertNil(viewModel.activeBitrateCap, "a Plex cap of 0 is never taken as the stream's cap")
        XCTAssertFalse(viewModel.activeCapIsUnmeasuredDefault)

        viewModel.watchForMeasuredBandwidth(generation: PlayerViewModel.PlaybackGeneration(itemID: movie, attempt: viewModel.playbackAttempt))
        XCTAssertNil(viewModel.bandwidthUpgradeTask, "no upward renegotiation on Plex")
        viewModel.considerSustainedUpgrade()
        XCTAssertFalse(viewModel.adaptiveUpgradeInFlight)
        await Task.yield()
        let after = await (viewModel.client as? FakeMediaServerClient)?.calls ?? []
        XCTAssertFalse(after.contains("startBandwidthMeasurementIfNeverRun"))
    }

    // MARK: - Durable reports

    func testReportFlushUsesPlexClientForPlexReport() async throws {
        let (manager, server) = try await plexSession()
        try routeMetadata()
        JellyfinRouteStub.routes["GET /:/timeline"] = (200, "")
        let store = PlaybackReportStore(defaults: defaults)
        store.enqueue(PendingPlaybackReport(
            serverID: server.id, itemID: movie, playSessionID: "ps", kind: .progress, positionTicks: 600_000_000
        ))

        await PlaybackReportDelivery(store: store, sessionManager: manager).flush()

        let sent = JellyfinRouteStub.requests("GET", "/:/timeline")
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.host, "plex.example")
        XCTAssertEqual(sent.first?.query["ratingKey"], movie)
        XCTAssertTrue(store.reports.isEmpty, "delivered and dropped")
    }

    // MARK: - Track memory

    /// Review Focus 3 / ruling F17.
    func testTrackMemoryKeysPlexItemsByServer() throws {
        let onA = PlaybackTrackMemory.key(itemID: "12", serverID: "plex-a", kind: .plex)
        let onB = PlaybackTrackMemory.key(itemID: "12", serverID: "plex-b", kind: .plex)
        XCTAssertNotEqual(onA, onB)
        XCTAssertEqual(PlaybackTrackMemory.key(itemID: "12", serverID: "jf", kind: .jellyfin), "12", "Jellyfin key is the id")
        XCTAssertNotEqual(
            PlaybackTrackMemory.seriesKey(seriesID: "7", serverID: "plex-a", kind: .plex),
            PlaybackTrackMemory.seriesKey(seriesID: "7", serverID: "plex-b", kind: .plex)
        )
        XCTAssertEqual(PlaybackTrackMemory.seriesKey(seriesID: "7", serverID: "plex-a", kind: .plex), "plex:plex-a:series:7")

        let memory = PlaybackTrackMemory(defaults: defaults)
        let subtitle = PlaybackTrackMemory.Subtitle(language: "eng", displayTitle: "English", isExternal: false)
        memory.remember(
            key: onA, seriesKey: PlaybackTrackMemory.seriesKey(seriesID: "7", serverID: "plex-a", kind: .plex),
            subtitle: subtitle, audio: nil
        )
        XCTAssertEqual(memory.recall(key: onA, seriesKey: nil)?.subtitle, subtitle)
        XCTAssertNil(memory.recall(
            key: onB, seriesKey: PlaybackTrackMemory.seriesKey(seriesID: "7", serverID: "plex-b", kind: .plex)
        ), "another server's item 12 and series 7 are other titles")

        // Jellyfin memory written before the seam is still found.
        memory.remember(itemID: "jf-item", seriesID: "jf-series", subtitle: subtitle, audio: nil)
        XCTAssertEqual(memory.recall(
            key: PlaybackTrackMemory.key(itemID: "other", serverID: nil, kind: .jellyfin),
            seriesKey: PlaybackTrackMemory.seriesKey(seriesID: "jf-series", serverID: nil, kind: .jellyfin)
        )?.subtitle, subtitle)

        let plexPlayer = PlayerViewModel(client: PlexClient(
            serverID: "plex-a", baseURL: try url(plexURL), token: "t", accountUUID: "u", machineIdentifier: "m"
        ))
        XCTAssertEqual(plexPlayer.trackMemoryKey("12"), "plex:plex-a:12")
        let jellyfinPlayer = PlayerViewModel(client: JellyfinClient())
        XCTAssertEqual(jellyfinPlayer.trackMemoryKey("12"), "12")
        XCTAssertEqual(jellyfinPlayer.trackMemorySeriesKey("7"), "series:7")
    }
}

// MARK: - Subtitles and the defaults that used to be JellyfinClient.shared

extension SeamCallSiteTests {
    func testSubtitleManagerUsesClientRequest() async throws {
        // Jellyfin: the request JellyfinGuardRailTests pins, built from the
        // saved server's URL and scoped token.
        let jellyfin = ServerConfig(
            id: "jf-sub", name: "jf", url: try url("https://jf.example:8920/base"), username: "tester", userId: "user-jf"
        )
        saveToken("scoped-tok", forKey: "accessToken.jf-sub")
        let manager = SessionManager(
            restoreOnLaunch: false, initialServers: [jellyfin], initialActiveServerId: jellyfin.id,
            initialDefaultServerId: jellyfin.id
        )
        let jellyfinRequest = await SubtitleManager.subtitleRequest(
            itemId: "i", subtitleIndex: 3, serverID: jellyfin.id, sessionManager: manager
        )
        XCTAssertEqual(jellyfinRequest?.url?.absoluteString, "https://jf.example:8920/base/Videos/i/i/Subtitles/3/Stream.vtt")
        XCTAssertEqual(jellyfinRequest?.value(forHTTPHeaderField: "X-Emby-Token"), "scoped-tok")

        // Plex, through the production path (the player passes its server
        // id, or nil for the active server): the server's PlexClient builds
        // the request; the external sidecar arrives as SRT.
        let (plexManager, plex) = try await plexSession()
        try routeMetadata()
        JellyfinRouteStub.routes["GET /library/streams/1442535"] = (200, """
        1
        00:00:01,500 --> 00:00:03,250
        Bonjour.

        2
        00:01:02,000 --> 00:01:04,000
        <i>Deuxième</i> ligne
        """)
        let subtitles = SubtitleManager()
        let session = stubbedSession()
        subtitles.urlSession = { session }

        for serverID in [plex.id, nil] {
            let loaded = await subtitles.loadSubtitles(
                itemId: movie, subtitleIndex: 1_442_535, mediaSourceId: "83566", serverID: serverID,
                sessionManager: plexManager
            )
            XCTAssertTrue(loaded, "serverID \(serverID ?? "nil")")
            XCTAssertEqual(subtitles.cues.map(\.text), ["Bonjour.", "Deuxième ligne"])
            XCTAssertEqual(subtitles.cues.first?.startTime ?? 0, 1.5, accuracy: 0.001)
            XCTAssertEqual(subtitles.cues.first?.endTime ?? 0, 3.25, accuracy: 0.001)
            XCTAssertEqual(subtitles.cues.last?.startTime ?? 0, 62, accuracy: 0.001)
        }
        let fetched = JellyfinRouteStub.requests("GET", "/library/streams/1442535")
        XCTAssertEqual(fetched.count, 2)
        XCTAssertEqual(fetched.first?.host, "plex.example")
        XCTAssertEqual(fetched.first?.headers["X-Plex-Token"], "plex-server-token")
        XCTAssertFalse(fetched.first?.url.contains("plex-server-token") ?? true, "the token travels in a header")
        XCTAssertTrue(JellyfinRouteStub.requests(host: "jf.example").isEmpty, "never the Jellyfin server")
    }

    func testParseSubtitleTextKeepsWebVTT() {
        let vtt = "WEBVTT\n\n00:00:02.294 --> 00:00:04.046 region:subtitle line:90%\nHi\n"
        let cues = SubtitleManager.parseSubtitleText(vtt)
        XCTAssertEqual(cues.map(\.text), ["Hi"])
        XCTAssertEqual(cues.first?.startTime ?? 0, 2.294, accuracy: 0.001)
    }

    func testSeasonWatchActionDefaultsToCurrentClient() async throws {
        let (manager, _) = try await plexSession()
        try routeMetadata()
        JellyfinRouteStub.routes["GET /:/scrobble"] = (200, "")

        try await SeasonWatchAction.markWatched.apply(seasonId: episode, sessionManager: manager)

        let sent = JellyfinRouteStub.requests("GET", "/:/scrobble")
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.host, "plex.example")
        XCTAssertEqual(sent.first?.query["key"], episode)
    }

    func testThemeSongsReadTheCurrentClientAndHeroTrailersStayOffPlex() async throws {
        let fake = FakeMediaServerClient(kind: .plex)
        let theme = try item("/library/metadata/1/theme/2", type: "Audio")
        await fake.configure { $0.themeSongs = [theme] }
        let player = ThemeSongPlayer(timings: ThemeSongTimings(startDelay: 0), currentClient: { fake })
        let themeId = try await player.resolver("s1")
        XCTAssertEqual(themeId, theme.id)

        let trailers = HeroTrailerController(timings: HeroTrailerTimings(startDelay: 0, crossFade: 0), currentClient: { fake })
        let source = try await trailers.resolver(movie)
        let stream = await trailers.streamBuilder("t1")
        XCTAssertNil(source)
        XCTAssertNil(stream)
        let calls = await fake.calls
        XCTAssertEqual(calls, ["getThemeSongs(s1)"], "no trailer lookups on Plex")
    }

    /// Carried from Task 10: Plex can show styled ASS/SSA only burned in
    /// (`PlexClient.burnsIn`); Jellyfin converts it to VTT, so only image
    /// formats burn there.
    func testPlexBurnsInStyledSubtitlesJellyfinOnlyImages() throws {
        let ass = try decode(MediaStream.self, #"{"Type":"Subtitle","Index":3,"Codec":"ass","Language":"eng","DisplayTitle":"English (ASS)"}"#)
        let pgs = try decode(MediaStream.self, #"{"Type":"Subtitle","Index":4,"Codec":"pgs","Language":"eng","DisplayTitle":"English (PGS)"}"#)
        let srt = try decode(MediaStream.self, #"{"Type":"Subtitle","Index":5,"Codec":"srt","Language":"eng","DisplayTitle":"English"}"#)
        let plex = PlayerViewModel(client: FakeMediaServerClient(kind: .plex))
        let jellyfin = PlayerViewModel(client: JellyfinClient())

        XCTAssertTrue(plex.subtitleBurnsIn(ass))
        XCTAssertTrue(plex.subtitleBurnsIn(pgs))
        XCTAssertFalse(plex.subtitleBurnsIn(srt))
        XCTAssertFalse(jellyfin.subtitleBurnsIn(ass), "Jellyfin serves ASS as VTT")
        XCTAssertTrue(jellyfin.subtitleBurnsIn(pgs))

        let pick = PlaybackTrackMemory.Subtitle(language: "eng", displayTitle: "English (ASS)", isExternal: false)
        plex.sessionSubtitlePreference = pick
        jellyfin.sessionSubtitlePreference = pick
        XCTAssertEqual(plex.trackRequest(mediaSourceId: "p1", streams: [ass, srt]).subtitleStreamIndex, 3, "Plex is asked to burn it")
        XCTAssertEqual(jellyfin.trackRequest(mediaSourceId: "p1", streams: [ass, srt]).subtitleStreamIndex, -1, "Jellyfin unchanged")

        // A language preference never starts a burn-in: on Plex it skips ASS.
        let preferred = PlaybackSelection.preferredSubtitleStream(
            from: [ass, srt], preferredLanguage: "eng", subtitlesEnabled: true, burnsIn: plex.subtitleBurnsIn
        )
        XCTAssertEqual(preferred?.index, 5)
    }

    /// Carried from Task 10: a remote-playback refusal shows Plex's own text
    /// once. The player asks once and never retries on its own.
    func testRemotePlaybackRefusalIsShownOnceWithPlexText() async throws {
        let fake = FakeMediaServerClient(kind: .plex)
        let movieItem = try item(movie)
        let message = "Remote playback requires an active Plex Pass on this server."
        await fake.configure {
            $0.items = [self.movie: movieItem]
            $0.playbackInfoError = PlexError.remotePlaybackRefused(message: message)
        }
        let viewModel = PlayerViewModel(client: fake)

        await viewModel.loadMedia(item: movieItem)

        XCTAssertEqual(viewModel.errorMessage, message, "Plex's words, not a label of ours")
        XCTAssertFalse(viewModel.isLoading)
        XCTAssertNil(viewModel.player)
        try await Task.sleep(for: .milliseconds(200))
        let calls = await fake.calls
        XCTAssertEqual(calls.filter { $0.hasPrefix("getPlaybackInfo(") }.count, 1, "asked once, never retried: \(calls)")
    }
}

// MARK: - Plex in-stream subtitles and the tracks really applied

extension SeamCallSiteTests {
    private static let subtitleStreamsJSON = """
    [{"Type":"Audio","Index":442529,"Codec":"truehd","Language":"eng"},
     {"Type":"Subtitle","Index":442532,"Codec":"srt","Language":"eng","DisplayTitle":"English","IsExternal":false},
     {"Type":"Subtitle","Index":1442535,"Codec":"srt","Language":"fra","DisplayTitle":"Français (SRT External)",
      "IsExternal":true,"DeliveryUrl":"/library/streams/1442535"}]
    """

    private func plexSource(embeddedOnly: Bool = false) throws -> MediaSourceInfo {
        var streams = try decode([MediaStream].self, Self.subtitleStreamsJSON)
        if embeddedOnly { streams.removeAll { $0.isExternal == true } }
        let data = try JSONEncoder().encode(streams)
        let json = String(bytes: data, encoding: .utf8) ?? "[]"
        return try decode(MediaSourceInfo.self, #"{"Id":"83566","TranscodingUrl":"/video/x.m3u8","MediaStreams":\#(json)}"#)
    }

    /// An embedded text pick on Plex goes into the request (Plex sends it as
    /// a WebVTT rendition); on Jellyfin it stays a sideloaded VTT.
    func testPlexEmbeddedTextPickTravelsInTheStream() throws {
        let streams = try decode([MediaStream].self, Self.subtitleStreamsJSON)
        let plex = PlayerViewModel(client: FakeMediaServerClient(kind: .plex))
        let jellyfin = PlayerViewModel(client: JellyfinClient())
        let embedded = PlaybackTrackMemory.Subtitle(language: "eng", displayTitle: "English", isExternal: false)
        plex.sessionSubtitlePreference = embedded
        jellyfin.sessionSubtitlePreference = embedded
        XCTAssertEqual(plex.trackRequest(mediaSourceId: "83566", streams: streams).subtitleStreamIndex, 442_532)
        XCTAssertEqual(jellyfin.trackRequest(mediaSourceId: "83566", streams: streams).subtitleStreamIndex, -1)

        let external = PlaybackTrackMemory.Subtitle(language: "fra", displayTitle: "Français (SRT External)", isExternal: true)
        plex.sessionSubtitlePreference = external
        XCTAssertEqual(plex.trackRequest(mediaSourceId: "83566", streams: streams).subtitleStreamIndex, -1, "sideloaded")
    }

    func testPickingAnEmbeddedTextTrackOnPlexRebuildsTheStreamWithIt() async throws {
        let fake = FakeMediaServerClient(kind: .plex)
        let source = try plexSource()
        let movieItem = try decode(BaseItemDto.self, #"{"Id":"47673","Name":"m","Type":"Movie","MediaStreams":\#(Self.subtitleStreamsJSON)}"#)
        await fake.configure {
            $0.items = ["47673": movieItem]
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "ps")
        }
        let viewModel = PlayerViewModel(client: fake)
        viewModel.currentItem = movieItem
        viewModel.currentMediaSource = source
        viewModel.player = AVPlayer()
        viewModel.loadSubtitleTracks()
        let track = try XCTUnwrap(viewModel.subtitleTracks.first { $0.index == 442_532 })

        viewModel.selectSubtitleTrack(track)

        let deadline = Date().addingTimeInterval(5)
        var sent: StreamTrackRequest?
        while Date() < deadline {
            sent = await fake.lastTracks
            if sent != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(sent?.subtitleStreamIndex, 442_532, "the rebuilt stream is asked to carry it")
    }

    /// The safety net: a preference never auto-picks a Plex track only the
    /// stream can carry (it would fail to load on every play).
    func testPreferenceNeverAutoPicksAPlexInStreamTrack() throws {
        let settings = PlaybackSettings.shared
        let (enabled, language) = (settings.subtitlesEnabled, settings.preferredSubtitleLanguage)
        defer {
            settings.subtitlesEnabled = enabled
            settings.preferredSubtitleLanguage = language
        }
        settings.subtitlesEnabled = true
        settings.preferredSubtitleLanguage = "eng"

        let plex = PlayerViewModel(client: FakeMediaServerClient(kind: .plex))
        plex.currentMediaSource = try plexSource(embeddedOnly: true)
        plex.selectedSubtitleTrackId = "off"
        plex.applyPreferredSubtitles()
        XCTAssertEqual(plex.selectedSubtitleTrackId, "off")

        settings.preferredSubtitleLanguage = "fra"
        plex.currentMediaSource = try plexSource()
        plex.applyPreferredSubtitles()
        XCTAssertEqual(plex.selectedSubtitleTrackId, "1442535", "a sideloaded track still applies")

        // Jellyfin is unchanged: an embedded text track is a VTT it serves.
        settings.preferredSubtitleLanguage = "eng"
        let jellyfin = PlayerViewModel(client: JellyfinClient())
        jellyfin.currentMediaSource = try plexSource(embeddedOnly: true)
        jellyfin.applyPreferredSubtitles()
        XCTAssertEqual(jellyfin.selectedSubtitleTrackId, "442532")
    }

    func testInStreamLegibleOptionChoice() {
        typealias Option = PlaybackSelection.LegibleCandidate
        let options = [
            Option(language: "en", isForcedOnly: true), Option(language: "en", isForcedOnly: false),
            Option(language: "fr", isForcedOnly: false)
        ]
        XCTAssertEqual(PlaybackSelection.inStreamLegibleOptionIndex(options, language: "eng"), 1, "full track before forced")
        XCTAssertEqual(PlaybackSelection.inStreamLegibleOptionIndex(options, language: "fra"), 2)
        XCTAssertNil(PlaybackSelection.inStreamLegibleOptionIndex(options, language: "deu"), "two full tracks: no guess")
        XCTAssertEqual(PlaybackSelection.inStreamLegibleOptionIndex([Option(language: nil, isForcedOnly: false)], language: "eng"), 0)
        XCTAssertNil(PlaybackSelection.inStreamLegibleOptionIndex([], language: "eng"))
    }

    /// Carried from Task 10: the player's state follows what the server
    /// applied, not what was asked.
    func testRefusedPickLeavesTheMenusOnWhatPlays() async throws {
        var applied = try plexSource()
        applied = MediaSourceInfo(
            id: applied.id, path: nil, container: nil, supportsDirectPlay: false, supportsDirectStream: nil,
            supportsTranscoding: true, transcodingUrl: applied.transcodingUrl, mediaStreams: applied.mediaStreams,
            bitrate: nil, defaultAudioStreamIndex: 442_529
        )
        applied.appliedSubtitleStreamIndex = StreamTrackRequest.noSubtitle
        let requested = StreamTrackRequest(mediaSourceId: "83566", audioStreamIndex: 442_530, subtitleStreamIndex: 442_532)
        let effective = PlayerViewModel.appliedTracks(requested: requested, source: applied)
        XCTAssertEqual(effective.audioStreamIndex, 442_529)
        XCTAssertEqual(effective.subtitleStreamIndex, -1)
        let jellyfinSource = try decode(MediaSourceInfo.self, #"{"Id":"a","DefaultAudioStreamIndex":1}"#)
        XCTAssertEqual(PlayerViewModel.appliedTracks(requested: requested, source: jellyfinSource), requested, "Jellyfin honours the request")

        // Through setupPlayer: the menu does not tick the refused subtitle.
        let fake = FakeMediaServerClient(kind: .plex)
        let stream = try url("http://127.0.0.1:9/x.m3u8")
        await fake.configure {
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [applied], playSessionId: "ps")
            $0.hlsResolution = JellyfinClient.HLSStreamResolution(url: stream, pinnedVariant: false, pinnedMultivariantPlaylist: nil)
        }
        let viewModel = PlayerViewModel(client: fake)
        viewModel.sessionSubtitlePreference = PlaybackTrackMemory.Subtitle(language: "eng", displayTitle: "English", isExternal: false)
        viewModel.selectedSubtitleTrackId = "442532"
        let movieItem = try decode(BaseItemDto.self, #"{"Id":"47673","Name":"m","Type":"Movie","MediaStreams":\#(Self.subtitleStreamsJSON)}"#)
        try? await viewModel.setupPlayer(for: movieItem)
        let sent = await fake.lastTracks
        XCTAssertEqual(sent?.subtitleStreamIndex, 442_532, "asked for")
        XCTAssertEqual(viewModel.activeTrackRequest?.subtitleStreamIndex, -1, "not carried")
        XCTAssertEqual(viewModel.activeAudioStreamIndex, 442_529)
        XCTAssertEqual(viewModel.selectedSubtitleTrackId, "off")
    }
}
