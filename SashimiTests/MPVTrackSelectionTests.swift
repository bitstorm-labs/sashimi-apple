import XCTest
@testable import Sashimi

/// Audio and subtitle picks on mpv (plan 2, Task 5): on direct play the
/// engine switches tracks itself, mapped through `EngineTrackMap`; on a
/// server transcode today's renegotiation runs. Every pick is remembered for
/// the session and handed to the server's track store.
@MainActor
final class MPVTrackSelectionTests: XCTestCase {
    private static let staticURL = URL(fileURLWithPath: "/nonexistent/sashimi-mpv-tracks.mkv")
    private static let subtitleURL = URL(string: "http://stub.local/Videos/movie-1/movie-1/Subtitles/4/Stream.vtt")

    override func setUp() async throws {
        try await super.setUp()
        setPlayerEngine(.mpv)
        let settings = PlaybackSettings.shared
        let saved = (settings.subtitlesEnabled, settings.preferredSubtitleLanguage, settings.preferredAudioLanguage)
        settings.subtitlesEnabled = false
        settings.preferredSubtitleLanguage = ""
        settings.preferredAudioLanguage = ""
        addTeardownBlock { @MainActor in
            settings.subtitlesEnabled = saved.0
            settings.preferredSubtitleLanguage = saved.1
            settings.preferredAudioLanguage = saved.2
        }
    }

    func testAudioPickOnDirectPlaySwitchesInEngineAndRemembers() async throws {
        let setup = try await playing()
        let (vm, engine, fake) = (setup.vm, setup.engine, setup.fake)

        vm.selectAudioTrack(vm.audioTracks[1])

        XCTAssertEqual(engine.selectedAudio, [2])
        XCTAssertEqual(vm.selectedAudioTrackId, "2")
        XCTAssertEqual(vm.sessionAudioPreference?.displayName, vm.audioTracks[1].displayName)
        await waitUntilCalled(fake, "storeTrackPicks")
        let stores = await fake.calls.filter { $0.hasPrefix("storeTrackPicks") }
        XCTAssertEqual(stores, ["storeTrackPicks(movie-1 source:movie-1 audio:2 subtitle:-1 clears:false)"])
        let infoCalls = await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        XCTAssertEqual(infoCalls.count, 1, "direct play switches in the engine, no new stream")
    }

    func testAudioPickOnTranscodeRebuildsStream() async throws {
        let setup = try await playing(transcode: true)
        let (vm, engine, fake) = (setup.vm, setup.engine, setup.fake)
        XCTAssertFalse(vm.usesEngineTrackSelection)

        vm.selectAudioTrack(try XCTUnwrap(vm.audioTracks.first { $0.index == 2 }))

        await waitUntil { await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }.count >= 2 }
        let lastTracks = await fake.lastTracks
        XCTAssertEqual(lastTracks?.audioStreamIndex, 2)
        XCTAssertEqual(engine.selectedAudio, [])
    }

    func testExternalSubtitleIsAddedOnceWithAuthHeaders() async throws {
        let setup = try await playing()
        let (vm, engine, fake) = (setup.vm, setup.engine, setup.fake)
        var request = URLRequest(url: try XCTUnwrap(Self.subtitleURL))
        request.setValue("secret-token", forHTTPHeaderField: "X-Emby-Token")
        await fake.configure { $0.subtitle = request }
        let external = try XCTUnwrap(vm.subtitleTracks.first { $0.index == 4 })

        vm.selectSubtitleTrack(external)
        await waitUntil { engine.externalSubtitles.count == 1 }
        vm.selectSubtitleTrack(external)
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(engine.externalSubtitles.count, 1)
        XCTAssertEqual(engine.externalSubtitles.first?.url, Self.subtitleURL)
        XCTAssertEqual(engine.externalSubtitles.first?.headers["X-Emby-Token"], "secret-token")
        XCTAssertFalse(engine.externalSubtitles.first?.url.absoluteString.contains("secret") ?? true)
        XCTAssertEqual(engine.externalSubtitles.first?.select, true)
        XCTAssertEqual(vm.selectedSubtitleTrackId, "4")
        XCTAssertEqual(vm.sessionSubtitlePreference?.isExternal, true)

        // Once mpv lists it, a later pick selects the added track by id.
        engine.emit { $0.subtitleTracks.append(Self.track(2, .subtitle, ff: nil, external: true)) }
        vm.selectSubtitleTrack(try XCTUnwrap(vm.subtitleTracks.first { $0.index == 5 }))
        vm.selectSubtitleTrack(external)
        XCTAssertEqual(engine.selectedSubtitle.suffix(2), [1, 2])
        XCTAssertEqual(engine.externalSubtitles.count, 1)
    }

    func testSubtitleOffTurnsEngineSubtitlesOff() async throws {
        let setup = try await playing()
        let (vm, engine, fake) = (setup.vm, setup.engine, setup.fake)
        vm.selectSubtitleTrack(try XCTUnwrap(vm.subtitleTracks.first { $0.index == 5 }))
        XCTAssertEqual(engine.selectedSubtitle.last, .some(1))
        XCTAssertNotNil(vm.sessionSubtitlePreference)

        vm.disableSubtitles()

        XCTAssertEqual(engine.selectedSubtitle.last, .some(nil))
        XCTAssertNil(vm.sessionSubtitlePreference)
        XCTAssertEqual(vm.selectedSubtitleTrackId, "off")
        XCTAssertFalse(PlaybackSettings.shared.subtitlesEnabled)
        await waitUntil { await fake.calls.filter { $0.hasPrefix("storeTrackPicks") }.count >= 2 }
        let stores = await fake.calls.filter { $0.hasPrefix("storeTrackPicks") }
        XCTAssertEqual(stores.last, "storeTrackPicks(movie-1 source:movie-1 audio:nil subtitle:-1 clears:true)")
    }

    /// The session's pick (here from the previous episode) reaches the
    /// engine once mpv has listed its tracks.
    func testSessionPicksApplyWhenTrackListArrives() async throws {
        let setup = try await playing(arriveTracks: false) { vm in
            vm.sessionAudioPreference = .init(language: "eng", displayName: "Commentary")
            vm.sessionSubtitlePreference = .init(language: "eng", displayTitle: "English SRT", isExternal: false)
        }
        let (vm, engine) = (setup.vm, setup.engine)
        XCTAssertEqual(engine.selectedAudio, [])
        XCTAssertEqual(engine.selectedSubtitle, [])

        engine.emit(Self.arriveTracks)

        XCTAssertEqual(engine.selectedAudio, [3])
        XCTAssertEqual(engine.selectedSubtitle, [1])
        XCTAssertEqual(vm.selectedAudioTrackId, "3")
        XCTAssertEqual(vm.selectedSubtitleTrackId, "5")

        // Later track-list changes don't re-apply.
        engine.emit { $0.selectedAudioTrackID = 3 }
        engine.emit { $0.subtitleTracks.append(Self.track(2, .subtitle, ff: nil, external: true)) }
        XCTAssertEqual(engine.selectedAudio, [3])
    }

    /// Menus tick what mpv reports, mapped back to the server's stream index.
    func testMenuTicksFollowTheEngine() async throws {
        let setup = try await playing()
        let (vm, engine, _) = (setup.vm, setup.engine, setup.fake)
        engine.emit {
            $0.selectedAudioTrackID = 2
            $0.selectedSubtitleTrackID = 1
        }
        vm.loadAllTracks()
        XCTAssertEqual(vm.selectedAudioTrackId, "2")
        XCTAssertEqual(vm.selectedSubtitleTrackId, "5")
        XCTAssertEqual(vm.audioTracks.map(\.id), ["1", "2", "3"])
        XCTAssertEqual(vm.subtitleTracks.map(\.id), ["off", "4", "5"])
    }

    func testJellyfinStoreTrackPicksSendsNothing() async throws {
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        defer {
            JellyfinClient.testURLProtocolClasses = []
            JellyfinRouteStub.reset()
        }
        let client = JellyfinClient(
            serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "token", userId: "user"
        )

        await client.storeTrackPicks(
            StreamTrackRequest(mediaSourceId: "movie-1", audioStreamIndex: 2, subtitleStreamIndex: -1, clearsStoredSubtitle: true),
            itemId: "movie-1"
        )

        XCTAssertTrue(JellyfinRouteStub.recorded.isEmpty)
    }

    // MARK: - Fixture

    /// A Jellyfin movie on mpv: video 0, audio 1 (TrueHD), 2 (AC-3),
    /// 3 (commentary), external SRT 4, embedded SRT 5. mpv lists aid 1...3
    /// (ff 1...3) and sid 1 (ff 5).
    private func playing(
        transcode: Bool = false, arriveTracks: Bool = true, before: (PlayerViewModel) -> Void = { _ in }
    ) async throws -> Playing {
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"""
            {"Id":"movie-1","Name":"m","Type":"Movie","RunTimeTicks":72000000000,
             "MediaStreams":[{"Type":"Video","Index":0,"VideoRangeType":"SDR"}]}
            """#.utf8))
        let transcodeField = transcode ? #","TranscodingUrl":"/videos/movie-1/master.m3u8""# : ""
        let source = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
            {"Id":"movie-1","Container":"mkv","SupportsDirectPlay":\#(!transcode)\#(transcodeField),
             "DefaultAudioStreamIndex":1,"MediaStreams":[
             {"Type":"Video","Index":0,"VideoRangeType":"SDR"},
             {"Type":"Audio","Index":1,"Language":"eng","Codec":"truehd","DisplayTitle":"English TrueHD","IsDefault":true},
             {"Type":"Audio","Index":2,"Language":"eng","Codec":"ac3","DisplayTitle":"English AC-3"},
             {"Type":"Audio","Index":3,"Language":"eng","Codec":"ac3","DisplayTitle":"Commentary"},
             {"Type":"Subtitle","Index":4,"Codec":"srt","Language":"eng","DisplayTitle":"English SDH","IsExternal":true},
             {"Type":"Subtitle","Index":5,"Codec":"srt","Language":"eng","DisplayTitle":"English SRT"}]}
            """#.utf8))
        let fake = FakeMediaServerClient(kind: .jellyfin)
        await fake.configure {
            $0.items = ["movie-1": item]
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "session-1")
            $0.playbackURL = Self.staticURL
            $0.hlsResolution = JellyfinClient.HLSStreamResolution(
                url: Self.staticURL, pinnedVariant: false, pinnedMultivariantPlaylist: nil
            )
        }
        let engine = FakePlaybackEngine(kind: .mpv)
        let vm = PlayerViewModel(client: fake)
        vm.trackMemory = PlaybackTrackMemory(defaults: UserDefaults(suiteName: "MPVTrackSelectionTests-\(UUID())") ?? .standard)
        vm.makePlaybackEngine = { _ in engine }
        vm.mpvAvailable = true
        vm.displaySupportsDolbyVision = { false }
        before(vm)

        await vm.loadMedia(item: item)
        XCTAssertNotNil(vm.engine)
        if arriveTracks { engine.emit(Self.arriveTracks) }
        vm.loadAllTracks()
        return Playing(vm: vm, engine: engine, fake: fake)
    }

    private struct Playing {
        let vm: PlayerViewModel
        let engine: FakePlaybackEngine
        let fake: FakeMediaServerClient
    }

    private static func arriveTracks(_ state: inout PlaybackEngineState) {
        state.audioTracks = [track(1, .audio, ff: 1), track(2, .audio, ff: 2), track(3, .audio, ff: 3)]
        state.subtitleTracks = [track(1, .subtitle, ff: 5)]
        state.selectedAudioTrackID = 1
    }

    private static func track(_ id: Int, _ kind: EngineTrack.Kind, ff: Int?, external: Bool = false) -> EngineTrack {
        EngineTrack(id: id, kind: kind, language: "eng", title: nil, codec: nil, channels: nil,
                    isDefault: false, isForced: false, isExternal: external, containerIndex: ff)
    }

    private func waitUntilCalled(_ fake: FakeMediaServerClient, _ prefix: String) async {
        await waitUntil { await fake.calls.contains { $0.hasPrefix(prefix) } }
    }

    private func waitUntil(_ condition: () async -> Bool) async {
        for _ in 0..<300 where !(await condition()) {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
