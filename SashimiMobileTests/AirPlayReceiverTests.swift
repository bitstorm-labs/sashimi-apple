import AVFoundation
import XCTest
@testable import SashimiMobile

/// AirPlay to a TV that isn't an Apple TV (#1199). The player and the file it
/// plays are real; the receiver is a switch.
@MainActor
final class AirPlayReceiverTests: XCTestCase {
    fileprivate let settings = PlaybackSettings.shared
    fileprivate var saved = (maxBitrate: 0, forceDirectPlay: false, audio: "", subtitles: false)
    fileprivate var suite = ""
    fileprivate var file = URL(fileURLWithPath: "/")
    fileprivate var players: [PlayerViewModel] = []

    override func setUp() async throws {
        try await super.setUp()
        saved = (settings.maxBitrate, settings.forceDirectPlay, settings.preferredAudioLanguage, settings.subtitlesEnabled)
        settings.maxBitrate = 0
        settings.forceDirectPlay = false
        settings.preferredAudioLanguage = ""
        settings.subtitlesEnabled = false
        suite = "airplay-\(UUID().uuidString)"
        file = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).mov")
        try await SilentRecording.write(to: file, seconds: 60, languages: ["eng", "jpn"])
        NetworkConnectionMonitor.shared.setMeteredForTesting(false)
    }

    override func tearDown() async throws {
        players.forEach { $0.beginStop() }
        players = []
        NetworkConnectionMonitor.shared.setMeteredForTesting(nil)
        settings.maxBitrate = saved.maxBitrate
        settings.forceDirectPlay = saved.forceDirectPlay
        settings.preferredAudioLanguage = saved.audio
        settings.subtitlesEnabled = saved.subtitles
        try? FileManager.default.removeItem(at: file)
        UserDefaults().removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    // MARK: A receiver takes over

    func testAnUnknownReceiverGetsTheSafeStreamAtOnceWithTheViewersPlaceAndTracks() async throws {
        let play = try await playing()
        play.vm.sessionAudioPreference = PlayerViewModel.AudioPreference(language: "jpn", displayName: "Japanese")
        play.vm.sessionSubtitlePreference = Self.english
        XCTAssertTrue(play.vm.applySessionSubtitlePreference())
        try await sendToReceiver(play)

        let request = await play.client.requests.last ?? ""
        for part in ["maxBitrate:12000000", "maxWidth:1920", "forceTranscode:true", "allowVideoStreamCopy:false", "allowAudioStreamCopy:false"] {
            XCTAssertTrue(request.contains(part), "\(part) is missing: \(request)")
        }
        let (tracks, path) = await (play.client.lastTracks, play.client.lastTranscodingPath)
        XCTAssertEqual(tracks?.audioStreamIndex, 2)
        XCTAssertEqual(tracks?.subtitleStreamIndex, 3, "a text subtitle is burned in: the app's own never reaches the TV")
        XCTAssertEqual(path, "/videos/x/master.m3u8?a=b&enableTrickplay=false")
        XCTAssertEqual(play.vm.selectedSubtitleTrackId, "3")
        XCTAssertNil(play.vm.subtitleManager.currentCue)
        try await assertPosition(play, 20)
        XCTAssertNotEqual(play.vm.playbackIsPaused(), true)
    }

    func testTheSettingsSubtitleIsBurnedInToo() async throws {
        settings.subtitlesEnabled = true
        settings.preferredSubtitleLanguage = "eng"
        let play = try await playing()
        // Not what the menu says here: with no server the file can't load.
        try await sendToReceiver(play)
        let tracks = await play.client.lastTracks
        XCTAssertEqual(tracks?.subtitleStreamIndex, 3)
        XCTAssertNil(play.vm.sessionSubtitlePreference, "still not a pick")
    }

    func testAPickedQualityNeverGoesPastTheSafeOne() async throws {
        let play = try await playing()
        try await sendToReceiver(play)
        await play.vm.changeQuality(.quality4K40)
        var request = await play.client.requests.last ?? ""
        XCTAssertTrue(request.contains("maxBitrate:12000000 maxWidth:1920"), request)
        await play.vm.changeQuality(.quality720p)
        request = await play.client.requests.last ?? ""
        XCTAssertTrue(request.contains("maxBitrate:4000000 maxWidth:1280"), request)
        let tracks = await play.client.lastTracks
        XCTAssertEqual(tracks?.receiver, .safe)
    }

    func testPausedBeforeItStaysPaused() async throws {
        let play = try await playing()
        play.vm.pausePlayback()
        await wait { play.vm.playbackIsPaused() == true }
        try await sendToReceiver(play)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(play.vm.playbackIsPaused(), true)
    }

    func testAnAppleTVKeepsTheStream() async throws {
        let play = try await playing(takesFullStream: true)
        let player = play.vm.player
        let before = await play.client.requests.count
        play.route.isOnReceiver = true
        changed(play)
        try await Task.sleep(for: .milliseconds(600))
        let after = await play.client.requests.count
        XCTAssertEqual(after, before)
        XCTAssertTrue(play.vm.player === player)
        XCTAssertEqual(play.vm.receiver.stream, .full)
    }

    /// The app draws text subtitles over the picture, on this device only.
    func testAnAppleTVGetsItsSubtitleInThePictureAndNothingElseChanges() async throws {
        let play = try await playing(takesFullStream: true)
        play.vm.sessionSubtitlePreference = Self.english
        XCTAssertTrue(play.vm.applySessionSubtitlePreference())
        try await sendToReceiver(play, .full)
        let request = await play.client.requests.last ?? ""
        XCTAssertTrue(request.contains("maxBitrate:nil maxWidth:nil forceDirectPlay:false forceTranscode:false allowVideoStreamCopy:true"), request)
        let tracks = await play.client.lastTracks
        XCTAssertEqual(tracks?.subtitleStreamIndex, 3)
    }

    /// The Apple TV was already chosen when the title was opened.
    func testAnAppleTVChosenBeforehandGetsThePreferredSubtitle() async throws {
        settings.subtitlesEnabled = true
        settings.preferredSubtitleLanguage = "eng"
        let play = try await playing(takesFullStream: true, isAlreadyOnReceiver: true)
        await wait { play.vm.selectedSubtitleTrackId == "3" && !play.vm.transitionState.isTransitioning }
        let tracks = await play.client.lastTracks
        XCTAssertEqual(tracks?.subtitleStreamIndex, 3)
        XCTAssertEqual(tracks?.receiver, .full)
        XCTAssertEqual(play.vm.selectedSubtitleTrackId, "3")
    }

    func testAFlickerWhileTheReceiverIsLookedUpDoesNotEndTheLookup() async throws {
        let play = try await playing()
        play.vm.airPlay.takesFullStream = {
            try? await Task.sleep(for: .milliseconds(200))
            return false
        }
        play.route.isOnReceiver = true
        changed(play)
        try await Task.sleep(for: .milliseconds(50))
        play.route.isOnReceiver = false
        changed(play)
        try await Task.sleep(for: .milliseconds(20))
        try await sendToReceiver(play)
    }

    // MARK: AirPlay ends

    func testTheUsualStreamComesBackWhenAirPlayEnds() async throws {
        let play = try await playing()
        try await sendToReceiver(play)
        try await assertPosition(play, 20)
        let outgoing = play.vm.player
        play.route.isOnReceiver = false
        play.route.port = nil
        changed(play)
        await wait { play.vm.player !== outgoing && play.vm.isPlayerReady && !play.vm.transitionState.isTransitioning }
        let (tracks, request) = await (play.client.lastTracks, play.client.requests.last ?? "")
        XCTAssertNil(tracks?.receiver)
        XCTAssertTrue(request.contains("maxBitrate:nil maxWidth:nil forceDirectPlay:false forceTranscode:false allowVideoStreamCopy:true"), request)
        XCTAssertNil(play.vm.receiver.stream)
        try await assertPosition(play, 20)
    }

    /// The video leaves the receiver for a moment whenever its stream changes.
    func testAShortGapIsNotTheEndOfAirPlay() async throws {
        let play = try await playing()
        try await sendToReceiver(play)
        let player = play.vm.player
        play.route.isOnReceiver = false
        changed(play)
        try await Task.sleep(for: .milliseconds(120))
        play.route.isOnReceiver = true
        changed(play)
        try await Task.sleep(for: .milliseconds(1000))
        XCTAssertTrue(play.vm.player === player)
        XCTAssertEqual(play.vm.receiver.stream, .safe)
    }

    // MARK: Failures

    /// Not another HEVC or fMP4 stream: the safe one, then this device.
    func testAStreamThatNeverPlayedIsFollowedByTheSafeOneAndThenByThisDevice() async throws {
        let play = try await playing(takesFullStream: true)
        play.route.isOnReceiver = true
        changed(play)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(play.vm.receiver.stream, .full)

        try await fail(play)
        var tracks = await play.client.lastTracks
        XCTAssertEqual(tracks?.receiver, .safe)
        XCTAssertNil(play.vm.playbackNotice)

        try await fail(play)
        tracks = await play.client.lastTracks
        XCTAssertNil(tracks?.receiver)
        XCTAssertEqual(play.vm.player?.allowsExternalPlayback, false, "or it goes straight back to the TV")
        XCTAssertEqual(play.vm.playbackNotice, String(localized: "The AirPlay device couldn't play this video. Playing it here instead."))
        XCTAssertNil(play.vm.error)
        try await assertPosition(play, 20)

        // The TV can be tried again once AirPlay has been turned off.
        play.route.port = nil
        await wait { play.vm.player?.allowsExternalPlayback == true }
        XCTAssertEqual(play.vm.player?.allowsExternalPlayback, true)
        XCTAssertFalse(play.vm.receiver.isRefused)
    }

    func testAServerThatRefusesTheSafeStreamLeavesTheVideoOnThisDevice() async throws {
        let play = try await playing()
        let direct = play.direct
        await play.client.configure {
            $0.playbackInfoForBitrate = { bitrate in
                guard bitrate == nil else { throw FakeMediaServerClient.Failure() }
                return direct
            }
        }
        let outgoing = play.vm.player
        play.route.isOnReceiver = true
        changed(play)
        await wait { play.vm.error != nil || (play.vm.receiver.isRefused && play.vm.player !== outgoing && play.vm.isPlayerReady && !play.vm.isLoading) }
        XCTAssertNil(play.vm.error)
        XCTAssertNotNil(play.vm.playbackNotice)
        try await assertPosition(play, 20)
    }

    /// A slow link under a receiver that does play: the usual lower quality,
    /// but still in the stream it can read.
    func testAReceiverThatHasPlayedGetsTheUsualLadderInTheSafeStream() async throws {
        let play = try await playing()
        try await sendToReceiver(play)
        play.vm.recoveryAttempts = 1
        try await fail(play, reason: PlayerViewModel.stallRecoveryReason, hasPlayed: true)
        let (tracks, request) = await (play.client.lastTracks, play.client.requests.last ?? "")
        XCTAssertEqual(tracks?.receiver, .safe)
        XCTAssertTrue(request.contains("maxBitrate:4000000 maxWidth:1280"), request)
        XCTAssertFalse(play.vm.receiver.isRefused)
    }

    /// From an Apple TV straight to another TV: the video never leaves AirPlay.
    func testAnotherReceiverIsLookedUpAfresh() async throws {
        let play = try await playing(takesFullStream: true)
        play.route.isOnReceiver = true
        changed(play)
        await wait { play.vm.receiver.isChosen }
        play.vm.receiver.hasPlayed = true
        XCTAssertEqual(play.vm.receiver.stream, .full)

        play.vm.airPlay.takesFullStream = { false }
        play.route.port = Self.kitchen
        let outgoing = play.vm.player
        routeChanged(play)
        await wait { play.vm.receiver.stream == .safe && play.vm.player !== outgoing && play.vm.isPlayerReady && !play.vm.transitionState.isTransitioning }
        var tracks = await play.client.lastTracks
        XCTAssertEqual(tracks?.receiver, .safe)
        XCTAssertFalse(play.vm.receiver.hasPlayed)
        try await assertPosition(play, 20)

        // And back to the Apple TV, which gets its quality back.
        play.vm.airPlay.takesFullStream = { true }
        play.route.port = AirPlayRoute(id: "aa:bb-airplay", name: "Den")
        let safePlayer = play.vm.player
        routeChanged(play)
        await wait { play.vm.player !== safePlayer && play.vm.receiver.isChosen && play.vm.receiver.stream == .full && play.vm.isPlayerReady && !play.vm.transitionState.isTransitioning }
        tracks = await play.client.lastTracks
        XCTAssertEqual(tracks?.receiver, .full)
    }

    func testAnotherReceiverMayPlayAfterOneThatCouldNot() async throws {
        let play = try await playing()
        try await sendToReceiver(play)
        try await fail(play)
        XCTAssertEqual(play.vm.player?.allowsExternalPlayback, false)
        play.route.isOnReceiver = false
        // The same TV under another kind of route is not another one.
        play.route.port = AirPlayRoute(id: "aa:bb-screen", name: "Den")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(play.vm.receiver.isRefused)
        play.route.port = Self.kitchen
        await wait { play.vm.player?.allowsExternalPlayback == true }
        XCTAssertEqual(play.vm.player?.allowsExternalPlayback, true)
        XCTAssertFalse(play.vm.receiver.isRefused)
    }

    /// The TV drops the item while the resume seek is under way: the failed
    /// player reads zero and the pending place is gone.
    func testAFailedPlayerAtZeroDoesNotLoseTheViewersPlace() async throws {
        let play = try await playing()
        try await sendToReceiver(play)
        try await assertPosition(play, 20)
        play.vm.player?.pause()
        await wait { play.vm.playbackIsPaused() == true }
        await play.vm.player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        play.vm.pendingResumeTicks = 0
        try await fail(play)
        XCTAssertTrue(play.vm.receiver.isRefused)
        try await assertPosition(play, 20)
    }

    /// The next episode never starts on the TV: it goes on here from its own
    /// beginning, not from where the last one was.
    func testTheNextTitleDoesNotStartAtTheLastOnesPlace() async throws {
        let play = try await playing()
        try await sendToReceiver(play)
        play.vm.receiver.hasPlayed = true
        play.vm.receiver.placeTicks = 400_000_000
        // The video is off the TV while the title changes, and stays off.
        play.vm.airPlay.pollInterval = .seconds(30)
        play.route.isOnReceiver = false
        let next = try JSONDecoder().decode(
            BaseItemDto.self, from: Data(#"{"Id":"movie-2","Name":"n","Type":"Movie","RunTimeTicks":600000000}"#.utf8)
        )
        await play.client.configure { $0.items["movie-2"] = next }
        await play.vm.loadMedia(item: next)
        await wait { play.vm.isPlayerReady && !play.vm.transitionState.isTransitioning }
        play.vm.recoveryAttempts = 99
        play.vm.qualityStepDowns = 99
        await play.vm.attemptPlaybackRecovery(reason: "item-failed", itemID: "movie-2", attempt: play.vm.playbackAttempt)
        await wait { play.vm.isPlayerReady && !play.vm.transitionState.isTransitioning }
        XCTAssertTrue(play.vm.receiver.isRefused)
        try await assertPosition(play, 0)
    }

    /// The item fails only once, so the failure must not be dropped because
    /// the change that made it is still busy.
    func testAFailureDuringALongChangeIsStillActedOn() async throws {
        let play = try await playing()
        try await sendToReceiver(play)
        await stopPlaying(play)
        play.vm.transitionState.isTransitioning = true
        let generation = PlayerViewModel.PlaybackGeneration(itemID: "movie-1", attempt: play.vm.playbackAttempt)
        let wasTaken = await play.vm.take(.playHere)
        XCTAssertFalse(wasTaken)
        XCTAssertFalse(play.vm.receiver.isRefused, "nothing was done")
        let handled = Task { await play.vm.replaceFailedPlayer(generation: generation) }
        try await Task.sleep(for: .seconds(11))
        XCTAssertFalse(play.vm.receiver.isRefused)
        play.vm.transitionState.isTransitioning = false
        let isHandled = await handled.value
        XCTAssertTrue(isHandled)
        XCTAssertTrue(play.vm.receiver.isRefused)
    }

    func testASlowStartGetsTheSafeStreamOnceMore() async throws {
        let play = try await playing()
        try await sendToReceiver(play)
        try await fail(play, reason: PlayerViewModel.stallRecoveryReason)
        XCTAssertEqual(play.vm.receiver.stream, .safe)
        try await fail(play, reason: PlayerViewModel.stallRecoveryReason)
        XCTAssertTrue(play.vm.receiver.isRefused)
    }

    func testAFlickerIsNotPlaying() {
        let start = Date(timeIntervalSince1970: 0)
        var receiver = ReceiverPlayback(stream: .full)
        receiver.note(isPlaying: true, at: start)
        receiver.note(isPlaying: false, at: start + 2)
        receiver.note(isPlaying: true, at: start + 8)
        XCTAssertFalse(receiver.hasPlayed)
        XCTAssertEqual(receiver.step(ladderIsUsedUp: false), .send(.safe))
        receiver.note(isPlaying: false, at: start + 14)
        XCTAssertTrue(receiver.hasPlayed)
        XCTAssertNil(receiver.step(ladderIsUsedUp: false))
        XCTAssertEqual(receiver.step(ladderIsUsedUp: true), .send(.safe))
        receiver.stream = .safe
        XCTAssertEqual(receiver.step(ladderIsUsedUp: true), .playHere)
        XCTAssertNil(ReceiverPlayback().step(ladderIsUsedUp: true), "not on a receiver")
    }

    // MARK: Which receiver it is

    func testAppleTVsAndMacsAreRecognised() {
        for model in ["AppleTV14,1", "Mac14,3", "MacBookPro18,1", "iMac21,1"] {
            XCTAssertTrue(ReceiverStream.takesFullStream(model: model), model)
        }
        for model in ["OLED55C2", "QN65", "AudioAccessory5,1", nil] {
            XCTAssertFalse(ReceiverStream.takesFullStream(model: model), model ?? "none")
        }
        func isSame(_ name: String, _ id: String?) -> Bool {
            AirPlayReceiver.isSame(portName: "Den", portID: "aa:bb:cc:00:11:22-airplay", serviceName: name, deviceID: id)
        }
        XCTAssertTrue(isSame("Den", nil))
        XCTAssertTrue(isSame("Den (2)", "AA:BB:CC:00:11:22"))
        XCTAssertFalse(isSame("Kitchen", "AA:BB:CC:00:11:33"))
        XCTAssertFalse(isSame("Kitchen", ""))
    }

    /// iOS refuses to look for a service the app doesn't declare.
    func testTheAppMayLookForReceivers() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String], ["_airplay._tcp"])
    }

    // MARK: What the servers are asked for

    func testJellyfinIsAskedForTheSafeStreamAndNothingElse() async throws {
        let profile = await JellyfinClient.shared.videoDeviceProfile(
            engine: .avFoundation, streamingBitrate: 12_000_000, maxWidth: 3840, receiver: .safe
        )
        XCTAssertTrue(try XCTUnwrap(profile["DirectPlayProfiles"] as? [Any]).isEmpty)
        XCTAssertTrue(try XCTUnwrap(profile["SubtitleProfiles"] as? [Any]).isEmpty, "burned in")
        let targets = try XCTUnwrap(profile["TranscodingProfiles"] as? [[String: String]])
        XCTAssertEqual(targets.count, 1)
        XCTAssertEqual(targets.first?["Container"], "ts")
        XCTAssertEqual(targets.first?["VideoCodec"], "h264")
        XCTAssertEqual(targets.first?["AudioCodec"], "aac")
        XCTAssertEqual(targets.first?["MaxAudioChannels"], "2")
        let conditions = try XCTUnwrap(profile["CodecProfiles"] as? [[String: Any]])
            .flatMap { $0["Conditions"] as? [[String: Any]] ?? [] }
        func value(_ property: String) -> String? { conditions.first { $0["Property"] as? String == property }?["Value"] as? String }
        XCTAssertEqual(value("Width"), "1920")
        XCTAssertEqual(value("Height"), "1080")
        XCTAssertEqual(value("VideoRangeType"), "SDR")
        XCTAssertEqual(value("VideoBitDepth"), "8")
        XCTAssertTrue(JSONSerialization.isValidJSONObject(profile))

        let full = await JellyfinClient.shared.videoDeviceProfile(
            engine: .avFoundation, streamingBitrate: 80_000_000, maxWidth: nil, receiver: .full
        )
        XCTAssertTrue(try XCTUnwrap(full["SubtitleProfiles"] as? [Any]).isEmpty)
        XCTAssertFalse(try XCTUnwrap(full["DirectPlayProfiles"] as? [Any]).isEmpty)
    }

    func testPlexKeepsToItsStockStreamForTheSafeOne() {
        XCTAssertTrue(PlexClient.clientProfileQuery(segmentedSubtitles: false, receiver: .safe).isEmpty)
        for receiver in [ReceiverStream.full, nil] {
            let query = PlexClient.clientProfileQuery(segmentedSubtitles: false, receiver: receiver)
            XCTAssertTrue(query.first?.1.contains("eac3") == true)
        }
    }
}

// MARK: Helpers

private extension AirPlayReceiverTests {
    final class Route {
        var isOnReceiver = false
        var port: AirPlayRoute? = AirPlayRoute(id: "aa:bb-airplay", name: "Den")
    }

    struct Play {
        let vm: PlayerViewModel
        let client: FakeMediaServerClient
        let route: Route
        let direct: PlaybackInfoResponse
    }

    static let english = PlayerViewModel.SubtitlePreference(language: "eng", displayTitle: "English", isExternal: true)

    func info(transcoding: Bool) throws -> PlaybackInfoResponse {
        let delivery = transcoding ? #""TranscodingUrl":"/videos/x/master.m3u8?a=b""# : #""SupportsDirectPlay":true"#
        let source = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
        {"Id":"movie-1","Container":"mov","Bitrate":68000000,"SupportsTranscoding":true,\#(delivery),"MediaStreams":[
          {"Type":"Video","Index":0,"Width":3840,"Height":2160,"VideoRangeType":"SDR"},
          {"Type":"Audio","Index":1,"Language":"eng","DisplayTitle":"English","IsDefault":true},
          {"Type":"Audio","Index":2,"Language":"jpn","DisplayTitle":"Japanese"},
          {"Type":"Subtitle","Index":3,"Codec":"srt","Language":"eng","DisplayTitle":"English","IsExternal":true}]}
        """#.utf8))
        return PlaybackInfoResponse(mediaSources: [source], playSessionId: transcoding ? "converted" : "direct")
    }

    /// The file playing untouched on this device, twenty seconds in.
    func playing(takesFullStream: Bool = false, isAlreadyOnReceiver: Bool = false) async throws -> Play {
        let item = try JSONDecoder().decode(
            BaseItemDto.self, from: Data(#"{"Id":"movie-1","Name":"m","Type":"Movie","RunTimeTicks":600000000}"#.utf8)
        )
        let (direct, converted, url) = (try info(transcoding: false), try info(transcoding: true), file)
        let client = FakeMediaServerClient(kind: .jellyfin)
        await client.configure {
            $0.items = ["movie-1": item]
            $0.playbackInfo = direct
            $0.playbackInfoForBitrate = { $0 == nil ? direct : converted }
            $0.playbackURL = url
            $0.hlsResolution = JellyfinClient.HLSStreamResolution(url: url, pinnedVariant: false, pinnedMultivariantPlaylist: nil)
            $0.bandwidth = JellyfinClient.BandwidthStatus(
                measuredBitrate: 300_000_000, cap: 100_000_000, isLocalServer: false, isWired: false
            )
        }
        let route = Route()
        route.isOnReceiver = isAlreadyOnReceiver
        let vm = PlayerViewModel(client: client, reporter: SilentReporter())
        vm.trackMemory = PlaybackTrackMemory(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        vm.airPlay.pollInterval = .milliseconds(100)
        vm.airPlay.isShowing = { $0?.allowsExternalPlayback == true && route.isOnReceiver }
        vm.airPlay.route = { route.port }
        vm.airPlay.takesFullStream = { takesFullStream }
        players.append(vm)
        await vm.loadMedia(item: item)
        await wait { vm.isPlayerReady }
        XCTAssertTrue(vm.isPlayerReady, "the file plays")
        await vm.player?.seek(to: CMTime(value: 20, timescale: 1), toleranceBefore: .zero, toleranceAfter: .zero)
        return Play(vm: vm, client: client, route: route, direct: direct)
    }

    /// What AVPlayer's `isExternalPlaybackActive` does when it changes.
    func changed(_ play: Play) {
        play.vm.videoRouteChanged(
            isOnReceiver: play.route.isOnReceiver,
            generation: PlayerViewModel.PlaybackGeneration(itemID: "movie-1", attempt: play.vm.playbackAttempt)
        )
    }

    static let kitchen = AirPlayRoute(id: "cc:dd-airplay", name: "Kitchen")

    /// What the audio session's route notification does.
    func routeChanged(_ play: Play) {
        play.vm.airPlayRouteChanged(
            generation: PlayerViewModel.PlaybackGeneration(itemID: "movie-1", attempt: play.vm.playbackAttempt)
        )
    }

    func sendToReceiver(_ play: Play, _ stream: ReceiverStream = .safe, line: UInt = #line) async throws {
        let outgoing = play.vm.player
        play.route.isOnReceiver = true
        changed(play)
        await wait { play.vm.player != nil && play.vm.player !== outgoing && play.vm.isPlayerReady && !play.vm.transitionState.isTransitioning }
        XCTAssertFalse(play.vm.player === outgoing, "the stream was replaced", line: line)
        let tracks = await play.client.lastTracks
        XCTAssertEqual(tracks?.receiver, stream, line: line)
    }

    /// A TV that can't play the stream isn't playing it.
    func stopPlaying(_ play: Play, hasPlayed: Bool = false) async {
        play.vm.player?.pause()
        await wait { play.vm.playbackIsPaused() == true && play.vm.receiver.playingSince == nil }
        play.vm.receiver.hasPlayed = hasPlayed
    }

    func fail(_ play: Play, reason: String = "item-failed", hasPlayed: Bool = false) async throws {
        await stopPlaying(play, hasPlayed: hasPlayed)
        await play.vm.attemptPlaybackRecovery(reason: reason, itemID: "movie-1", attempt: play.vm.playbackAttempt)
        await wait { play.vm.isPlayerReady && !play.vm.transitionState.isTransitioning }
    }

    func assertPosition(_ play: Play, _ seconds: Double, line: UInt = #line) async throws {
        await wait { play.vm.isPlayerReady && play.vm.pendingResumeTicks == 0 }
        let now = try XCTUnwrap(play.vm.player?.currentTime().seconds, line: line)
        XCTAssertGreaterThan(now, seconds - 1.5, line: line)
        XCTAssertLessThan(now, seconds + 15, line: line)
    }

    func wait(_ seconds: Int = 10, for condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

private extension FakeMediaServerClient {
    var requests: [String] { calls.filter { $0.hasPrefix("getPlaybackInfo(") } }
}

@MainActor
private final class SilentReporter: PlayerPlaybackReporting {
    func reset() {}
    func prepareStopped(itemID: String, positionTicks: Int64, playSessionID: String?) {}
    func start(itemID: String, positionTicks: Int64, playSessionID: String?, playMethod: String) async {}
    func progress(itemID: String, positionTicks: Int64, isPaused: Bool, playSessionID: String?) async {}
    func stopped(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
    func completed(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
}
