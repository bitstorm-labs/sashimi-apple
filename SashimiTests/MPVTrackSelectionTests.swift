import XCTest
@testable import Sashimi

/// Audio and subtitle picks on mpv (plan 2, Task 5): on direct play the
/// engine switches tracks itself, mapped through `EngineTrackMap`; on a
/// server transcode today's renegotiation runs. Every pick is remembered for
/// the session and handed to the server's track store.
@MainActor
final class MPVTrackSelectionTests: XCTestCase {
    private static let subtitleURL = URL(string: "http://stub.local/Videos/movie-1/movie-1/Subtitles/4/Stream.vtt")

    override func setUp() async throws {
        try await super.setUp()
        setPlayerEngine(.mpv)
        setTrackSettings()
    }

    func testAudioPickOnDirectPlaySwitchesInEngineAndRemembers() async throws {
        let play = try await MPVTrackPlay.start()
        let (vm, engine, fake) = (play.vm, play.engine, play.fake)

        vm.selectAudioTrack(vm.audioTracks[1])

        XCTAssertEqual(engine.selectedAudio, [2])
        XCTAssertEqual(vm.selectedAudioTrackId, "2")
        XCTAssertEqual(vm.sessionAudioPreference?.displayName, vm.audioTracks[1].displayName)
        await waitForCondition("a stored pick") { await !play.storeCalls().isEmpty }
        let stores = await play.storeCalls()
        XCTAssertEqual(stores, ["storeTrackPicks(movie-1 source:movie-1 audio:2 subtitle:-1 clears:false)"])
        let infoCalls = await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        XCTAssertEqual(infoCalls.count, 1, "direct play switches in the engine, no new stream")
    }

    func testAudioPickOnTranscodeRebuildsStream() async throws {
        let play = try await MPVTrackPlay.start(transcode: true)
        let (vm, engine, fake) = (play.vm, play.engine, play.fake)
        XCTAssertFalse(vm.usesEngineTrackSelection)

        vm.selectAudioTrack(try XCTUnwrap(vm.audioTracks.first { $0.index == 2 }))

        await waitForCondition("a second PlaybackInfo") {
            await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }.count >= 2
        }
        let lastTracks = await fake.lastTracks
        XCTAssertEqual(lastTracks?.audioStreamIndex, 2)
        XCTAssertEqual(engine.selectedAudio, [])
    }

    /// A Jellyfin request authorized the client's way keeps its
    /// `Authorization` header for mpv; other API headers still stay behind.
    func testEngineAuthHeadersKeepTheAuthorizationHeader() {
        let headers = PlayerViewModel.engineAuthHeaders([
            "Authorization": "MediaBrowser Client=\"Sashimi\", Token=\"t\"",
            "Accept": "application/json",
            "X-Plex-Token": "p"
        ])

        XCTAssertEqual(headers, ["Authorization": "MediaBrowser Client=\"Sashimi\", Token=\"t\"", "X-Plex-Token": "p"])
    }

    func testExternalSubtitleIsAddedOnceWithAuthHeaders() async throws {
        let play = try await MPVTrackPlay.start()
        let (vm, engine, fake) = (play.vm, play.engine, play.fake)
        let url = try XCTUnwrap(Self.subtitleURL)
        var request = URLRequest(url: url)
        request.setValue("secret-token", forHTTPHeaderField: "X-Emby-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        await fake.configure { $0.subtitle = request }
        let external = try XCTUnwrap(vm.subtitleTracks.first { $0.index == 4 })

        vm.selectSubtitleTrack(external)
        await waitForCondition("the add") { engine.externalSubtitles.count == 1 }
        vm.selectSubtitleTrack(external)
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(engine.externalSubtitles.count, 1)
        XCTAssertEqual(engine.externalSubtitles.first?.url, url)
        XCTAssertEqual(engine.externalSubtitles.first?.headers, ["X-Emby-Token": "secret-token"], "only the credential")
        XCTAssertFalse(url.absoluteString.contains("secret"))
        XCTAssertEqual(engine.externalSubtitles.first?.select, true)
        XCTAssertEqual(vm.selectedSubtitleTrackId, "4")
        XCTAssertEqual(vm.sessionSubtitlePreference?.isExternal, true)

        // Once mpv lists it, a later pick selects the added track by id.
        engine.emit {
            $0.subtitleTracks.append(MPVTrackPlay.track(2, .subtitle, ff: nil, external: true, filename: url.absoluteString))
            $0.selectedSubtitleTrackID = 2
        }
        vm.selectSubtitleTrack(try XCTUnwrap(vm.subtitleTracks.first { $0.index == 5 }))
        vm.selectSubtitleTrack(external)
        XCTAssertEqual(engine.selectedSubtitle.suffix(2), [1, 2])
        XCTAssertEqual(engine.externalSubtitles.count, 1)
    }

    func testSubtitleOffTurnsEngineSubtitlesOff() async throws {
        let play = try await MPVTrackPlay.start()
        let (vm, engine) = (play.vm, play.engine)
        vm.selectSubtitleTrack(try XCTUnwrap(vm.subtitleTracks.first { $0.index == 5 }))
        XCTAssertEqual(engine.selectedSubtitle.last, .some(1))
        XCTAssertNotNil(vm.sessionSubtitlePreference)

        vm.disableSubtitles()

        XCTAssertEqual(engine.selectedSubtitle.last, .some(nil))
        XCTAssertNil(vm.sessionSubtitlePreference)
        XCTAssertEqual(vm.selectedSubtitleTrackId, "off")
        XCTAssertFalse(PlaybackSettings.shared.subtitlesEnabled)
        await waitForCondition("two stored picks") { await play.storeCalls().count >= 2 }
        let stores = await play.storeCalls()
        XCTAssertEqual(stores.last, "storeTrackPicks(movie-1 source:movie-1 audio:nil subtitle:-1 clears:true)")
    }

    /// The session's pick (here from the previous episode) reaches the
    /// engine once mpv has listed its tracks.
    func testSessionPicksApplyWhenTrackListArrives() async throws {
        let play = try await MPVTrackPlay.start(arrive: nil) { vm in
            vm.sessionAudioPreference = .init(language: "eng", displayName: "Commentary")
            vm.sessionSubtitlePreference = .init(language: "eng", displayTitle: "English SRT", isExternal: false)
        }
        let (vm, engine) = (play.vm, play.engine)
        XCTAssertEqual(engine.selectedAudio, [])
        XCTAssertEqual(engine.selectedSubtitle, [])

        engine.emit(MPVTrackPlay.jellyfinTracks)

        XCTAssertEqual(engine.selectedAudio, [3])
        XCTAssertEqual(engine.selectedSubtitle, [1])
        XCTAssertEqual(vm.selectedAudioTrackId, "3")
        XCTAssertEqual(vm.selectedSubtitleTrackId, "5")

        // Later track-list changes don't re-apply.
        engine.emit { $0.selectedAudioTrackID = 3 }
        engine.emit { $0.subtitleTracks.append(MPVTrackPlay.track(2, .subtitle, ff: nil, external: true)) }
        XCTAssertEqual(engine.selectedAudio, [3])
    }

    /// Menus tick what mpv reports, mapped back to the server's stream index.
    func testMenuTicksFollowTheEngine() async throws {
        let play = try await MPVTrackPlay.start()
        let (vm, engine) = (play.vm, play.engine)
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
}
