import MediaPlayer
import XCTest
@testable import Sashimi

/// #998: the player's loads and stream rebuilds against Done, a pick made
/// mid-transition, and the shared system surfaces (remote commands, Now
/// Playing) that outlive one view model.
///
/// Driven through API that existed before the fix (`loadMedia`,
/// `changeQuality`, `beginStop`, the fake client's calls), so the file
/// compiles against the old code and each test fails there on its assertion.
@MainActor
final class PlayerLoadRaceTests: XCTestCase {
    private let itemID = "movie-998"

    // MARK: - Done during a load

    /// Done while the item itself is being fetched: the load must not put the
    /// item back and build a player (and ask for a stream) behind a closed
    /// screen.
    func testDoneWhileTheItemIsFetchedStartsNoPlayer() async throws {
        let (fake, item) = try await makeClient()
        await fake.configure { $0.holds = ["getItem"] }
        let vm = makeViewModel(client: fake, engine: FakePlaybackEngine(kind: .mpv))

        let load = Task { await vm.loadMedia(item: item) }
        try await waitUntilHolding("getItem", on: fake)
        vm.beginStop(reason: .userStop)
        await fake.release("getItem")
        await load.value

        XCTAssertFalse(vm.hasActivePlayback, "a player was built after Done")
        XCTAssertNil(vm.currentItem, "the stopped item came back")
        XCTAssertNil(vm.errorMessage)
        let calls = await fake.calls
        XCTAssertFalse(calls.contains { $0.hasPrefix("getPlaybackInfo") }, "a stream was asked for after Done")
    }

    /// Done while PlaybackInfo is in flight: the answer must not become a
    /// player, and the abandoned load is not an error.
    func testDoneWhileTheStreamIsNegotiatedStartsNoPlayer() async throws {
        let (fake, item) = try await makeClient()
        await fake.configure { $0.holds = ["getPlaybackInfo"] }
        let vm = makeViewModel(client: fake, engine: FakePlaybackEngine(kind: .mpv))

        let load = Task { await vm.loadMedia(item: item) }
        try await waitUntilHolding("getPlaybackInfo", on: fake)
        vm.beginStop(reason: .userStop)
        await fake.release("getPlaybackInfo")
        await load.value

        XCTAssertFalse(vm.hasActivePlayback, "a player was built after Done")
        XCTAssertNil(vm.errorMessage, "a load overtaken by Done is not a failure")
    }

    /// Done during a quality rebuild: the rebuilt stream must not come up
    /// (it would buffer, and on a transcode keep a server session running).
    func testDoneDuringAQualityRebuildLeavesNoPlayer() async throws {
        let (fake, item) = try await makeClient()
        let vm = makeViewModel(client: fake, engine: FakePlaybackEngine(kind: .mpv))
        await vm.loadMedia(item: item)
        XCTAssertTrue(vm.hasActivePlayback)

        await fake.configure { $0.holds = ["getPlaybackInfo"] }
        let rebuild = Task { await vm.changeQuality(.quality720p) }
        try await waitUntilHolding("getPlaybackInfo", on: fake)
        vm.beginStop(reason: .userStop)
        await fake.release("getPlaybackInfo")
        await rebuild.value

        XCTAssertFalse(vm.hasActivePlayback, "the rebuild built a player after Done")
        XCTAssertNil(vm.errorMessage)
    }

    // MARK: - Nothing to play itself

    /// A collection's page has a Play button, and only a show has an episode
    /// to look for (#1158).
    func testPlayingACollectionSaysWhatToDo() async throws {
        let messages = [
            "BoxSet": "This collection can't be played directly. Pick a title to play.",
            "Folder": "This folder can't be played directly. Pick a title to play.",
            "Playlist": "This playlist can't be played directly. Pick a title to play.",
            "MusicAlbum": "This can't be played directly. Pick a title to play.",
            "Series": "Couldn't find an episode of \"Bond\" to play"
        ]
        for (type, message) in messages {
            let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"c","Name":"Bond","Type":"\#(type)"}"#.utf8))
            let fake = FakeMediaServerClient(kind: .jellyfin)
            await fake.configure { $0.items = ["c": item] }
            let vm = makeViewModel(client: fake, engine: FakePlaybackEngine(kind: .mpv))

            await vm.loadMedia(item: item)

            XCTAssertEqual(vm.errorMessage, message)
            XCTAssertEqual(PlayerScreenPhase.resolve(for: vm), .error)
            let calls = await fake.calls
            XCTAssertFalse(calls.contains { $0.hasPrefix("getPlaybackInfo") }, type)
        }
    }

    // MARK: - A pick during a transition

    /// A quality pick while another transition holds the player is refused;
    /// the viewer is told rather than left waiting for a switch.
    func testAQualityPickDuringATransitionSaysItDidNotTake() async throws {
        let vm = PlayerViewModel(client: FakeMediaServerClient(kind: .jellyfin), reporter: SilentReporter())
        vm.currentItem = try movie()
        vm.transitionState.isTransitioning = true
        let before = vm.selectedQuality

        await vm.changeQuality(.quality480p)

        XCTAssertNotNil(vm.playbackNotice, "the refused pick was dropped without a word")
        XCTAssertEqual(vm.selectedQuality, before, "the menu must not claim a pick that was not applied")
    }

    // MARK: - mpv readiness

    /// mpv: ready once the file is open, as AVPlayer's item is. Keyed on the
    /// first frame, an audio-only item never got there and the player screen
    /// kept its loading cover over it for good.
    func testAnOpenFileOnMPVIsReadyWithoutAFrame() async throws {
        let (fake, item) = try await makeClient()
        let engine = FakePlaybackEngine(kind: .mpv)
        let vm = makeViewModel(client: fake, engine: engine)
        await vm.loadMedia(item: item)
        XCTAssertFalse(vm.isPlayerReady)

        engine.emit { $0.duration = 7200; $0.isPlaying = true }

        XCTAssertTrue(vm.isPlayerReady)
    }

    // MARK: - Shared system surfaces

    /// An old player's view model going away after the next one published
    /// its Now Playing card must not clear that card (or, with it, the lock
    /// screen and headset controls).
    func testAnOldPlayerCleaningUpKeepsTheNewPlayersNowPlaying() throws {
        let old = PlayerViewModel(client: FakeMediaServerClient(kind: .jellyfin), reporter: SilentReporter())
        let new = PlayerViewModel(client: FakeMediaServerClient(kind: .jellyfin), reporter: SilentReporter())
        old.updateNowPlayingInfo(item: try movie(id: "old-998", name: "Old"))
        new.updateNowPlayingInfo(item: try movie(id: "new-998", name: "New"))
        addTeardownBlock { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }

        old.cleanupRemoteCommands()

        let title = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String
        XCTAssertEqual(title, "New")

        new.cleanupRemoteCommands()
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo, "the card's own player still clears it")
    }

    // MARK: - Teardown

    /// Leaving drops the session's audio pick along with its subtitle pick;
    /// both are remembered for the item, not kept on the stopped session.
    func testLeavingDropsTheSessionsAudioPick() async throws {
        let vm = PlayerViewModel(client: FakeMediaServerClient(kind: .jellyfin), reporter: SilentReporter())
        vm.setCurrentItem(try movie(id: "audio-pick-\(UUID().uuidString)"))
        vm.sessionAudioPreference = .init(language: "jpn", displayName: "Japanese")

        await vm.beginStop(reason: .userStop).value

        XCTAssertNil(vm.sessionAudioPreference)
    }

    // MARK: - Helpers

    private func movie(id: String? = nil, name: String = "m") throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(#"""
            {"Id":"\#(id ?? itemID)","Name":"\#(name)","Type":"Movie","RunTimeTicks":72000000000}
            """#.utf8))
    }

    /// A movie served as a direct-play MKV, so the load runs on mpv.
    private func makeClient() async throws -> (FakeMediaServerClient, BaseItemDto) {
        setPlayerEngine(.mpv)
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"""
            {"Id":"\#(itemID)","Name":"m","Type":"Movie","RunTimeTicks":72000000000,
             "MediaStreams":[{"Type":"Video","Index":0,"VideoRangeType":"SDR"}]}
            """#.utf8))
        let source = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
            {"Id":"\#(itemID)","Container":"mkv","SupportsDirectPlay":true,"MediaStreams":[
             {"Type":"Video","Index":0,"VideoRangeType":"SDR"},
             {"Type":"Audio","Index":1,"Language":"eng","IsDefault":true}]}
            """#.utf8))
        let fake = FakeMediaServerClient(kind: .jellyfin)
        let id = itemID
        await fake.configure {
            $0.items = [id: item]
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "session-998")
            $0.playbackURL = URL(fileURLWithPath: "/nonexistent/sashimi-998.mkv")
        }
        return (fake, item)
    }

    private func makeViewModel(client: FakeMediaServerClient, engine: FakePlaybackEngine) -> PlayerViewModel {
        let vm = PlayerViewModel(client: client, reporter: SilentReporter())
        vm.makePlaybackEngine = { _ in engine }
        vm.mpvAvailable = true
        vm.displaySupportsDolbyVision = { false }
        return vm
    }

    private func waitUntilHolding(_ call: String, on fake: FakeMediaServerClient) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while await !fake.isHolding(call) {
            guard ContinuousClock.now < deadline else { return XCTFail("\(call) was never called") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// Swallows every report.
@MainActor
private final class SilentReporter: PlayerPlaybackReporting {
    func reset() {}
    func prepareStopped(itemID: String, positionTicks: Int64, playSessionID: String?) {}
    func start(itemID: String, positionTicks: Int64, playSessionID: String?, playMethod: String) async {}
    func progress(itemID: String, positionTicks: Int64, isPaused: Bool, playSessionID: String?) async {}
    func stopped(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
    func completed(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
}
