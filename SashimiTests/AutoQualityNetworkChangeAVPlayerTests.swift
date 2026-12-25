import AVFoundation
import XCTest
// Compiled into both test targets (project.yml lists it under
// SashimiMobileTests' sources too): iPhone, iPad and Mac only have AVPlayer.
#if os(tvOS)
import SwiftUI
import UIKit
@testable import Sashimi
#else
@testable import SashimiMobile
#endif

/// The move to cellular (#1089) on AVPlayer, playing a real file: a silent
/// recording with an English track, a second English one (a commentary) and a
/// Japanese one.
@MainActor
final class AutoQualityNetworkChangeAVPlayerTests: XCTestCase {
    private let monitor = NetworkConnectionMonitor.shared
    private let settings = PlaybackSettings.shared
    private var saved = (maxBitrate: 0, forceDirectPlay: false, audio: "", subtitles: false)
    private var savedSubtitleLanguage = ""
    private var suite = ""
    private var file = URL(fileURLWithPath: "/")
    private var players: [PlayerViewModel] = []

    override func setUp() async throws {
        try await super.setUp()
        saved = (settings.maxBitrate, settings.forceDirectPlay, settings.preferredAudioLanguage, settings.subtitlesEnabled)
        savedSubtitleLanguage = settings.preferredSubtitleLanguage
        settings.maxBitrate = 0
        settings.forceDirectPlay = false
        settings.preferredAudioLanguage = ""
        settings.subtitlesEnabled = false
        suite = "network-change-av-\(UUID().uuidString)"
        file = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).mov")
        try await SilentRecording.write(to: file, seconds: 60, languages: ["eng", "eng", "jpn"])
        monitor.setMeteredForTesting(false)
    }

    override func tearDown() async throws {
        players.forEach { $0.beginStop() }
        players = []
        monitor.setMeteredForTesting(nil)
        settings.maxBitrate = saved.maxBitrate
        settings.forceDirectPlay = saved.forceDirectPlay
        settings.preferredAudioLanguage = saved.audio
        settings.subtitlesEnabled = saved.subtitles
        settings.preferredSubtitleLanguage = savedSubtitleLanguage
        try? FileManager.default.removeItem(at: file)
        UserDefaults().removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    func testTheStreamFollowsWithPositionSpeedAndSubtitle() async throws {
        let play = try await playing()
        play.vm.setPlaybackSpeed(1.5)
        play.vm.sessionSubtitlePreference = PlayerViewModel.SubtitlePreference(
            language: "eng", displayTitle: "English", isExternal: true
        )
        var subtitles: [String?] = []
        let watch = play.vm.$selectedSubtitleTrackId.dropFirst().sink { subtitles.append($0) }
        defer { watch.cancel() }

        let player = try await switchPlayer(play)
        XCTAssertEqual(play.vm.activeBitrateCap, 4_000_000)
        XCTAssertEqual(PlaybackSpeed.current(of: player), 1.5)
        XCTAssertTrue(subtitles.contains("4"), "the subtitle was picked again: \(subtitles)")
        try await assertPosition(play, 20)
        XCTAssertNil(play.vm.error)
    }

    /// A subtitle that is part of the picture has to be asked for again.
    func testABurnedInSubtitleSurvives() async throws {
        let play = try await playing()
        play.vm.sessionSubtitlePreference = PlayerViewModel.SubtitlePreference(
            language: "eng", displayTitle: "English PGS", isExternal: false
        )
        _ = try await switchPlayer(play)
        let tracks = await play.client.lastTracks
        XCTAssertEqual(tracks?.subtitleStreamIndex, 5)
        XCTAssertEqual(play.vm.selectedSubtitleTrackId, "5")
    }

    /// Apple's own Audio tab selects on the player item and tells nobody.
    func testAnAudioTrackPickedInApplesMenuCarriesOver() async throws {
        for (option, stream) in [(2, 3), (1, 2)] {
            let play = try await playing()
            let item = try XCTUnwrap(play.vm.player?.currentItem)
            let loaded = try await item.asset.loadMediaSelectionGroup(for: .audible)
            let group = try XCTUnwrap(loaded)
            XCTAssertEqual(group.options.count, 3)
            item.select(group.options[option], in: group)
            await wait(3) { play.vm.sessionAudioPreference != nil }

            _ = try await switchPlayer(play)
            let tracks = await play.client.lastTracks
            XCTAssertEqual(tracks?.audioStreamIndex, stream, "the track that was playing")
            monitor.setMeteredForTesting(false)
        }
    }

    // MARK: - The switch itself goes wrong

    func testARefusedLowerStreamGivesWayToTheEarlierOne() async throws {
        let play = try await playing(kind: .plex)
        let direct = play.direct
        await play.client.configure {
            $0.playbackInfoForBitrate = { bitrate in
                guard bitrate != nil else { throw FakeMediaServerClient.Failure() }
                return direct
            }
        }
        try await assertGoesBack(play)
        XCTAssertNotEqual(play.vm.playbackIsPaused(), true)
    }

    /// The server hands out a URL whose stream then can't be played.
    func testALowerStreamThatFailsAfterLoadingGivesWayToTheEarlierOne() async throws {
        let play = try await playing()
        await breakLowerStream(play)
        try await assertGoesBack(play)
        XCTAssertNotEqual(play.vm.playbackIsPaused(), true)
    }

    /// The new stream stalls, and the usual rebuild for that is refused too.
    /// (Paused, so it certainly hasn't played yet.)
    func testAFailedRecoveryOfTheLowerStreamGivesWayToTheEarlierOne() async throws {
        let play = try await playing(kind: .plex)
        _ = try await switchPlayer(play) { self.pressPause(play.vm) }
        let direct = play.direct
        await play.client.configure {
            $0.playbackInfoForBitrate = { bitrate in
                guard bitrate == 100_000_000 else { throw FakeMediaServerClient.Failure() }
                return direct
            }
        }
        await play.vm.attemptPlaybackRecovery(
            reason: PlayerViewModel.stallRecoveryReason, itemID: "movie-1", attempt: play.vm.playbackAttempt
        )
        XCTAssertNil(play.vm.error)
        XCTAssertEqual(play.vm.activeBitrateCap, 100_000_000)
    }

    /// The server accepts the smaller stream and never sends any of it: no
    /// error, only stalls. Lower tiers get their chance first (the link may
    /// be slow); the earlier stream comes back when they are used up.
    func testALowerStreamThatNeverSendsAnythingGivesWayToTheEarlierOneInTheEnd() async throws {
        let silent = try SilentServer()
        defer { silent.close() }
        let play = try await playing()
        let outgoing = play.vm.player
        await breakLowerStream(play, url: silent.url)
        try await goCellular(play, during: nil)
        await wait { play.vm.player != nil && play.vm.player !== outgoing && !play.vm.transitionState.isTransitioning }

        var caps: [Int] = []
        while play.vm.playSessionId == "lower", caps.count < 12 {
            caps.append(play.vm.activeBitrateCap ?? 0)
            XCTAssertNil(play.vm.error)
            // What the stall watchdog does after eight seconds of nothing.
            await play.vm.attemptPlaybackRecovery(
                reason: PlayerViewModel.stallRecoveryReason, itemID: "movie-1", attempt: play.vm.playbackAttempt
            )
        }
        XCTAssertEqual(caps.first, 4_000_000)
        XCTAssertLessThan(caps.last ?? .max, 4_000_000, "stepped down first: \(caps)")
        try await assertIsBack(play)
    }

    // MARK: - Pressed during the switch

    func testAPauseDuringTheSwitchIsKept() async throws {
        let play = try await playing(kind: .plex)
        let player = try await switchPlayer(play) { self.pressPause(play.vm) }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(player.timeControlStatus, .paused)
        try await assertPosition(play, 20)
        play.vm.resumePlayback()
        XCTAssertNotEqual(player.timeControlStatus, .paused)
    }

    /// Paused during the switch, and then the new stream fails.
    func testThePauseIsKeptWhenTheEarlierStreamComesBack() async throws {
        let play = try await playing(kind: .plex)
        await breakLowerStream(play)
        try await assertGoesBack(play) { self.pressPause(play.vm) }
        XCTAssertEqual(play.vm.playbackIsPaused(), true)
    }

    #if os(tvOS)
    /// The Speed menu in the transport bar set AVPlayer behind the view
    /// model's back, so the next stream started at 1x.
    func testTheSpeedPickedInTheTransportBarSurvives() async throws {
        let play = try await playing()
        let player = try XCTUnwrap(play.vm.player)
        let screen = TVPlayerView(player: player, viewModel: play.vm, item: play.item, onDismiss: {})
        let speeds = screen.buildMenus().compactMap { $0 as? UIMenu }.first { $0.title == String(localized: "Speed") }
        let action = try XCTUnwrap(speeds?.children.compactMap { $0 as? UIAction }.first { $0.title == "1.5×" })
        action.performWithSender(nil, target: nil)
        XCTAssertEqual(PlaybackSpeed.current(of: player), 1.5)

        let next = try await switchPlayer(play)
        XCTAssertEqual(PlaybackSpeed.current(of: next), 1.5)
    }

    private func pressPause(_ vm: PlayerViewModel) { vm.pausePlayback() }
    #else
    /// The button, the space bar and the menu bar.
    private func pressPause(_ vm: PlayerViewModel) { vm.togglePlayPause() }

    func testASkipDuringTheSwitchIsKept() async throws {
        let play = try await playing(kind: .plex)
        _ = try await switchPlayer(play) { play.vm.skip(by: 10) }
        try await assertPosition(play, 30)
    }
    #endif

    // MARK: - A subtitle that needs the video converted (#1008)

    /// "Always Play Original" is on, and an image subtitle can only be drawn
    /// into the picture: the viewer is told that the video is converted.
    func testAnImageSubtitleSaysTheVideoIsConverted() async throws {
        try await assertSaysTheVideoIsConverted(.jellyfin)
    }

    func testAnImageSubtitleFromPlexSaysTheVideoIsConverted() async throws {
        try await assertSaysTheVideoIsConverted(.plex)
    }

    private func assertSaysTheVideoIsConverted(_ kind: ServerKind) async throws {
        let play = try await playing(kind: kind)
        settings.forceDirectPlay = true
        let notices = try await noticesPicking(5, in: play)
        let (calls, tracks) = await (play.client.calls, play.client.lastTracks)
        XCTAssertTrue(calls.last { $0.hasPrefix("getPlaybackInfo") }?.contains("forceDirectPlay:false") == true)
        XCTAssertEqual(tracks?.subtitleStreamIndex, 5)
        XCTAssertEqual(notices, [Self.converting])
    }

    /// Nothing is overridden with the setting off: the subtitle's name, as before.
    func testAnImageSubtitleIsNamedWithTheSettingOff() async throws {
        let notices = try await noticesPicking(5, in: try await playing())
        XCTAssertFalse(notices.contains(Self.converting), "\(notices)")
        XCTAssertTrue(notices.last?.contains("English PGS") == true, "\(notices)")
    }

    /// Plex sends a text subtitle beside the video, not in the picture.
    func testAPlexTextSubtitleIsNotCalledAConversion() async throws {
        let play = try await playing(kind: .plex)
        let source = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
        {"Id":"movie-1","Container":"mov","SupportsDirectPlay":true,"MediaStreams":[
          {"Type":"Audio","Index":1,"Language":"eng","DisplayTitle":"English","IsDefault":true},
          {"Type":"Subtitle","Index":6,"Codec":"srt","Language":"eng","DisplayTitle":"English SRT","IsExternal":false}]}
        """#.utf8))
        await play.client.configure { $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "text") }
        play.vm.currentMediaSource = source
        settings.forceDirectPlay = true
        let notices = try await noticesPicking(6, in: play)
        XCTAssertFalse(notices.contains(Self.converting), "\(notices)")
        XCTAssertTrue(notices.first?.contains("English SRT") == true, "\(notices)")
    }

    private static let converting = String(localized: "Converting this video to show these subtitles.")

    /// Picks a subtitle in the menu; what the player says until the new
    /// stream is in.
    private func noticesPicking(_ index: Int, in play: Play) async throws -> [String] {
        let vm = play.vm
        // As the player's view does once the video is in.
        vm.loadAllTracks()
        let track = try XCTUnwrap(vm.subtitleTracks.first { $0.index == index })
        var notices: [String] = []
        let watch = vm.$playbackNotice.sink { notice in
            if let notice, notices.last != notice { notices.append(notice) }
        }
        defer { watch.cancel() }
        let outgoing = vm.player
        vm.selectSubtitleTrack(track)
        await wait { vm.player != nil && vm.player !== outgoing && !vm.transitionState.isTransitioning }
        XCTAssertFalse(vm.player === outgoing, "the stream was replaced")
        XCTAssertNil(vm.error)
        return notices
    }

    // MARK: - Helpers

    private struct Play {
        let vm: PlayerViewModel
        let client: FakeMediaServerClient
        let item: BaseItemDto
        /// The untouched file, and what the server makes of it at a cap.
        let direct: PlaybackInfoResponse
    }

    private nonisolated static let onCellular = JellyfinClient.BandwidthStatus(
        measuredBitrate: nil, cap: 4_000_000, isLocalServer: false, isWired: false, skippedOnMeteredNetwork: true
    )
    private nonisolated static let onWiFi = JellyfinClient.BandwidthStatus(
        measuredBitrate: 300_000_000, cap: 100_000_000, isLocalServer: false, isWired: false
    )

    private func info(transcoding: Bool) throws -> PlaybackInfoResponse {
        let delivery = transcoding ? #""TranscodingUrl":"/videos/x/master.m3u8""# : #""SupportsDirectPlay":true"#
        let source = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
        {"Id":"movie-1","Container":"mov","Bitrate":68000000,"SupportsTranscoding":true,\#(delivery),"MediaStreams":[
          {"Type":"Video","Index":0,"Width":3840,"Height":2160,"VideoRangeType":"SDR"},
          {"Type":"Audio","Index":1,"Language":"eng","DisplayTitle":"English","IsDefault":true},
          {"Type":"Audio","Index":2,"Language":"eng","DisplayTitle":"English Commentary"},
          {"Type":"Audio","Index":3,"Language":"jpn","DisplayTitle":"Japanese"},
          {"Type":"Subtitle","Index":4,"Codec":"srt","Language":"eng","DisplayTitle":"English","IsExternal":true},
          {"Type":"Subtitle","Index":5,"Codec":"pgs","Language":"eng","DisplayTitle":"English PGS","IsExternal":false}]}
        """#.utf8))
        return PlaybackInfoResponse(mediaSources: [source], playSessionId: transcoding ? "lower" : "direct")
    }

    /// The file playing untouched on Auto, twenty seconds in.
    private func playing(kind: ServerKind = .jellyfin) async throws -> Play {
        monitor.setMeteredForTesting(false)
        let item = try JSONDecoder().decode(
            BaseItemDto.self, from: Data(#"{"Id":"movie-1","Name":"m","Type":"Movie","RunTimeTicks":600000000}"#.utf8)
        )
        let (direct, url) = (try info(transcoding: false), file)
        let client = FakeMediaServerClient(kind: kind)
        await client.configure {
            $0.items = ["movie-1": item]
            $0.playbackInfo = direct
            $0.playbackURL = url
            $0.hlsResolution = JellyfinClient.HLSStreamResolution(url: url, pinnedVariant: false, pinnedMultivariantPlaylist: nil)
            $0.bandwidth = Self.onWiFi
        }
        let vm = PlayerViewModel(client: client, reporter: QuietReporter())
        vm.trackMemory = PlaybackTrackMemory(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        vm.mpvAvailable = false
        vm.networkPollInterval = .milliseconds(20)
        vm.networkSettleTime = .milliseconds(200)
        players.append(vm)
        await vm.loadMedia(item: item)
        await wait { vm.isPlayerReady }
        XCTAssertTrue(vm.isPlayerReady, "the file plays")
        await vm.player?.seek(to: CMTime(value: 20, timescale: 1), toleranceBefore: .zero, toleranceAfter: .zero)
        standDownStallWatchdog(vm)
        return Play(vm: vm, client: client, item: item, direct: direct)
    }

    /// The first 15 seconds of a stream are watched for a stall, and no
    /// automatic change happens meanwhile. Not worth waiting out here.
    private func standDownStallWatchdog(_ vm: PlayerViewModel) {
        vm.stallWatchdogTask?.cancel()
        vm.stallWatchdogTask = nil
    }

    /// Moves to cellular and returns the player of the smaller stream.
    /// `during` runs while the server is being asked, with no player up.
    private func switchPlayer(_ play: Play, during: (() -> Void)? = nil) async throws -> AVPlayer {
        let outgoing = play.vm.player
        let lower = try info(transcoding: true)
        await play.client.configure { client in
            let direct = client.playbackInfo
            client.playbackInfoForBitrate = { $0 == nil ? lower : direct }
        }
        try await goCellular(play, during: during)
        await wait { play.vm.player != nil && play.vm.player !== outgoing && play.vm.isPlayerReady }
        let player = try XCTUnwrap(play.vm.player)
        XCTAssertFalse(player === outgoing, "the stream was replaced")
        return player
    }

    private func goCellular(_ play: Play, during: (() -> Void)?) async throws {
        await play.client.configure {
            $0.bandwidth = Self.onCellular
            if during != nil { $0.holds = ["getPlaybackInfo"] }
        }
        monitor.setMeteredForTesting(true)
        guard let during else { return }
        let deadline = ContinuousClock.now + .seconds(10)
        while await !play.client.isHolding("getPlaybackInfo"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(play.vm.player, "between two players")
        during()
        await play.client.release("getPlaybackInfo")
    }

    private func breakLowerStream(_ play: Play, url: URL = URL(fileURLWithPath: "/nonexistent/lower.mov")) async {
        let direct = play.direct
        guard let lower = try? info(transcoding: true) else { return XCTFail("fixture") }
        await play.client.configure {
            $0.playbackInfoForBitrate = { $0 == 100_000_000 ? direct : lower }
            $0.hlsResolution = JellyfinClient.HLSStreamResolution(
                url: url, pinnedVariant: false, pinnedMultivariantPlaylist: nil
            )
        }
    }

    /// Moves to cellular, where the smaller stream doesn't work: the file
    /// comes back at the same place, with no error and no second try.
    private func assertGoesBack(_ play: Play, during: (() -> Void)? = nil, line: UInt = #line) async throws {
        let outgoing = play.vm.player
        try await goCellular(play, during: during)
        await wait {
            // A local file can be ready before the change has finished.
            play.vm.error != nil || (play.vm.player !== outgoing && play.vm.isPlayerReady
                && !play.vm.isLoading && play.vm.playSessionId == "direct")
        }
        try await assertIsBack(play, line: line)
    }

    private func assertIsBack(_ play: Play, line: UInt = #line) async throws {
        await wait { play.vm.error != nil || play.vm.isPlayerReady }
        XCTAssertNil(play.vm.error, line: line)
        XCTAssertNil(play.vm.errorMessage, line: line)
        XCTAssertFalse(play.vm.isLoading, line: line)
        XCTAssertTrue(play.vm.isPlayerReady, line: line)
        XCTAssertEqual(play.vm.activeBitrateCap, 100_000_000, "the earlier stream", line: line)
        XCTAssertEqual(play.vm.selectedQuality, .auto, line: line)
        try await assertPosition(play, 20, line: line)

        let player = play.vm.player
        standDownStallWatchdog(play.vm)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertTrue(play.vm.player === player, "not again for this title", line: line)
        XCTAssertNil(play.vm.error, line: line)
    }

    /// The player's own clock, once the resume seek has landed.
    private func assertPosition(_ play: Play, _ seconds: Double, line: UInt = #line) async throws {
        await wait { play.vm.pendingResumeTicks == 0 }
        let now = try XCTUnwrap(play.vm.player?.currentTime().seconds, line: line)
        XCTAssertGreaterThan(now, seconds - 1.5, line: line)
        XCTAssertLessThan(now, seconds + 15, line: line)
    }

    private func wait(_ seconds: Int = 10, for condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// Accepts connections on this machine and never answers.
private final class SilentServer {
    struct Failed: Error {}
    let url: URL
    private let descriptor: Int32

    init() throws {
        descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        // Port 0: any free one. The system completes the handshakes itself.
        let (socket, size) = (descriptor, length)
        let isListening = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, size) == 0 && listen(socket, 64) == 0 && getsockname(socket, $0, &length) == 0
            }
        }
        guard isListening, let url = URL(string: "http://localhost:\(UInt16(bigEndian: address.sin_port))/master.m3u8") else {
            Darwin.close(socket)
            throw Failed()
        }
        self.url = url
    }

    func close() { Darwin.close(descriptor) }
}

/// Silence with one alternate audio track per language, uncompressed so no
/// encoder is needed.
enum SilentRecording {
    struct Failed: Error {}

    static func write(to url: URL, seconds: Int, languages: [String]) async throws {
        let rate = 8000
        var format = AudioStreamBasicDescription(
            mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
        )
        var description: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &format, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &description
        )
        guard let description else { throw Failed() }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let inputs = languages.map { language in
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: description)
            input.languageCode = language
            return input
        }
        inputs.forEach { writer.add($0) }
        writer.add(AVAssetWriterInputGroup(inputs: inputs, defaultInput: inputs.first))
        guard writer.startWriting() else { throw writer.error ?? Failed() }
        writer.startSession(atSourceTime: .zero)
        for second in 0..<seconds {
            for input in inputs {
                let sample = try silentSecond(at: second, rate: rate, description: description)
                while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
                guard input.append(sample) else { throw writer.error ?? Failed() }
            }
        }
        inputs.forEach { $0.markAsFinished() }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failed() }
    }

    private static func silentSecond(at second: Int, rate: Int, description: CMAudioFormatDescription) throws -> CMSampleBuffer {
        let bytes = rate * 2
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        )
        guard let block else { throw Failed() }
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: description, sampleCount: rate,
            presentationTimeStamp: CMTime(value: Int64(second), timescale: 1), packetDescriptions: nil, sampleBufferOut: &sample
        )
        guard let sample else { throw Failed() }
        return sample
    }
}

@MainActor
private final class QuietReporter: PlayerPlaybackReporting {
    func reset() {}
    func prepareStopped(itemID: String, positionTicks: Int64, playSessionID: String?) {}
    func start(itemID: String, positionTicks: Int64, playSessionID: String?, playMethod: String) async {}
    func progress(itemID: String, positionTicks: Int64, isPaused: Bool, playSessionID: String?) async {}
    func stopped(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
    func completed(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
}
