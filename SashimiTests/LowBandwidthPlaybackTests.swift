import XCTest
@testable import Sashimi

/// #586: a remote iPad on a slow link was handed 7-10 Mbps streams with no
/// tier below 480p @ 4 Mbps, and stall recovery rebuilt them at the same
/// bitrate, so they stalled and restarted over and over.
final class LowBandwidthPlaybackTests: XCTestCase {
    // MARK: - Tiers

    func testLowBandwidthTiersExist() {
        XCTAssertEqual(QualityOption.quality720pLow.maxBitrate, 2_000_000)
        XCTAssertEqual(QualityOption.quality720pLow.maxWidth, 1280)
        XCTAssertEqual(QualityOption.quality480p.maxBitrate, 1_000_000)
        XCTAssertEqual(QualityOption.quality480p.maxWidth, 854)
        XCTAssertEqual(QualityOption.quality360p.maxBitrate, 720_000)
        XCTAssertEqual(QualityOption.quality360p.maxWidth, 640)
    }

    func testMenuSectionsKeepTheOriginalTiersFirst() {
        XCTAssertEqual(QualityOption.standardTiers, [
            .auto, .quality4K120, .quality4K80, .quality4K40, .quality4K20, .quality1080p, .quality720p
        ])
        XCTAssertEqual(QualityOption.lowBandwidthTiers, [.quality720pLow, .quality480p, .quality360p])
    }

    func testMenuTitlesDistinguishTiersSharingAResolution() {
        XCTAssertEqual(QualityOption.auto.menuTitle, "Auto")
        XCTAssertEqual(QualityOption.quality720p.menuTitle, "720p · 4 Mbps")
        XCTAssertEqual(QualityOption.quality720pLow.menuTitle, "720p · 2 Mbps")
        XCTAssertEqual(QualityOption.quality360p.menuTitle, "360p · 720 kbps")
        XCTAssertEqual(Set(QualityOption.allCases.map(\.menuTitle)).count, QualityOption.allCases.count)
    }

    func testRawValuesAreStable() {
        XCTAssertEqual(QualityOption.allCases.map(\.rawValue),
                       ["auto", "4k-120m", "4k-80m", "4k-40m", "4k-20m", "1080", "720", "720-2m", "480-1m", "360", "original"])
    }

    func testBitrateLabel() {
        XCTAssertEqual(PlaybackSelection.bitrateLabel(20_000_000), "20 Mbps")
        XCTAssertEqual(PlaybackSelection.bitrateLabel(9_500_000), "9.5 Mbps")
        XCTAssertEqual(PlaybackSelection.bitrateLabel(720_000), "720 kbps")
    }

    // MARK: - Step-down

    func testStepDownHalvesToTheNextTierWithItsWidth() {
        XCTAssertEqual(QualityOption.steppedDown(fromBitrate: 120_000_000), .quality4K40)
        XCTAssertEqual(QualityOption.steppedDown(fromBitrate: 40_000_000), .quality4K20)
        XCTAssertEqual(QualityOption.steppedDown(fromBitrate: 20_000_000), .quality1080p)
        XCTAssertEqual(QualityOption.steppedDown(fromBitrate: 8_000_000), .quality720p)
        XCTAssertEqual(QualityOption.steppedDown(fromBitrate: 4_000_000), .quality720pLow)
        XCTAssertEqual(QualityOption.steppedDown(fromBitrate: 2_000_000), .quality480p)
        XCTAssertEqual(QualityOption.steppedDown(fromBitrate: 1_000_000), .quality360p)
    }

    func testLiveAutoStreamStepsToA4MbpsTier() {
        // The observed 9.5 Mbps Auto stream.
        XCTAssertEqual(QualityOption.steppedDown(fromBitrate: 9_500_000), .quality720p)
    }

    func testStepDownStopsAtTheFloor() {
        XCTAssertNil(QualityOption.steppedDown(fromBitrate: 720_000))
        XCTAssertNil(QualityOption.steppedDown(fromBitrate: 500_000))
    }

    func testRepeatedStepDownsTerminate() {
        var bitrate = 100_000_000
        var steps = 0
        while let lower = QualityOption.steppedDown(fromBitrate: bitrate), let next = lower.maxBitrate {
            XCTAssertLessThan(next, bitrate)
            bitrate = next
            steps += 1
        }
        XCTAssertEqual(bitrate, QualityOption.floorBitrate)
        XCTAssertLessThanOrEqual(steps, QualityOption.allCases.count)
    }

    // MARK: - Recovery plan

    private typealias Plan = PlaybackRecoveryPlan

    func testSlowLinkStepsDownImmediately() {
        // Segments arriving at 6 Mbps for a 9.5 Mbps stream.
        let throughput = Plan.Throughput(observedBitrate: 6_000_000, indicatedBitrate: 9_500_000)
        XCTAssertEqual(
            Plan.decide(isStall: true, rebuildAttempts: 0, currentBitrate: 9_500_000, throughput: throughput),
            .stepDown(to: .quality720p)
        )
    }

    func testFastLinkFreezeStillGetsTheSameQualityRebuild() {
        // jellyfin#16070 on a LAN: throughput is many times the stream's, the
        // session is what's wedged. Same-quality rebuild, copy allowed.
        let throughput = Plan.Throughput(observedBitrate: 300_000_000, indicatedBitrate: 20_000_000)
        XCTAssertEqual(
            Plan.decide(isStall: true, rebuildAttempts: 0, currentBitrate: 20_000_000, throughput: throughput),
            .rebuild(allowVideoStreamCopy: true, allowAudioStreamCopy: true)
        )
    }

    func testSecondStallWithoutEvidenceStepsDown() {
        XCTAssertEqual(
            Plan.decide(isStall: true, rebuildAttempts: 1, currentBitrate: 4_000_000, throughput: nil),
            .stepDown(to: .quality720pLow)
        )
    }

    func testErrorsKeepTheLegacyEscalation() {
        XCTAssertEqual(
            Plan.decide(isStall: false, rebuildAttempts: 0, currentBitrate: 8_000_000, throughput: nil),
            .rebuild(allowVideoStreamCopy: true, allowAudioStreamCopy: true)
        )
        XCTAssertEqual(
            Plan.decide(isStall: false, rebuildAttempts: 1, currentBitrate: 8_000_000, throughput: nil),
            .rebuild(allowVideoStreamCopy: false, allowAudioStreamCopy: false)
        )
        XCTAssertEqual(
            Plan.decide(isStall: false, rebuildAttempts: 2, currentBitrate: 8_000_000, throughput: nil),
            .giveUp
        )
    }

    func testAtTheFloorRecoveryEnds() {
        XCTAssertEqual(
            Plan.decide(isStall: true, rebuildAttempts: 2, currentBitrate: 720_000, throughput: nil),
            .giveUp
        )
    }

    func testMissingAccessLogIsNotBandwidthEvidence() {
        XCTAssertFalse(Plan.isBandwidthLimited(nil))
        XCTAssertFalse(Plan.isBandwidthLimited(.init(observedBitrate: 0, indicatedBitrate: 4_000_000)))
        XCTAssertFalse(Plan.isBandwidthLimited(.init(observedBitrate: 4_000_000, indicatedBitrate: -1)))
    }

    // MARK: - Recovery in the view model

    @MainActor
    func testRepeatedStallsStepTheStreamDown() async {
        let item = BaseItemDto(
            id: "episode-1", name: "Test", type: .episode,
            seriesName: nil, seriesId: nil, seasonId: nil, parentId: nil,
            indexNumber: nil, parentIndexNumber: nil, overview: nil,
            runTimeTicks: nil, userData: nil, imageTags: nil,
            backdropImageTags: nil, parentBackdropImageTags: nil,
            primaryImageAspectRatio: nil, mediaType: nil, libraryName: nil, productionYear: nil,
            communityRating: nil, officialRating: nil, genres: nil,
            taglines: nil, people: nil, criticRating: nil,
            premiereDate: nil, chapters: nil, path: nil, remoteTrailers: nil, localTrailerCount: nil, mediaStreams: nil
        )
        var requests: [(bitrate: Int?, width: Int?, copy: Bool)] = []
        let viewModel = PlayerViewModel(client: JellyfinClient(), recoverySetup: { _, bitrate, width, copy in
            requests.append((bitrate, width, copy))
        })
        viewModel.currentItem = item
        viewModel.selectedQuality = .quality720p

        let stall = PlayerViewModel.stallRecoveryReason
        for _ in 0..<3 {
            await viewModel.attemptPlaybackRecovery(reason: stall, itemID: item.id, attempt: viewModel.playbackAttempt)
        }

        // First: the seek-freeze rebuild at the same quality. Then down a tier
        // each time, with the tier's width, never the same bitrate again.
        XCTAssertEqual(requests.map(\.bitrate), [4_000_000, 2_000_000, 1_000_000])
        XCTAssertEqual(requests.map(\.width), [1280, 1280, 854])
        XCTAssertEqual(requests.map(\.copy), [true, false, false])
        XCTAssertEqual(viewModel.selectedQuality, .quality480p)
        XCTAssertEqual(viewModel.qualityStatusLabel, "480p · 1 Mbps")
        XCTAssertNotNil(viewModel.playbackNotice)
        viewModel.clearPlaybackNotice()
    }

    // MARK: - Original (mpv)

    /// "Original" on mpv: the file as it is. No cap (not even Settings'),
    /// direct play forced, and no Auto constrained retry, even on a remote
    /// link that would make Auto ask again for a lighter stream.
    @MainActor
    func testOriginalForcesDirectPlayWithNoCap() async throws {
        let harness = try await makeOriginalHarness(settingsCap: 8_000_000)
        try? await harness.viewModel.setupPlayer(for: harness.item)
        let calls = await harness.playbackInfoCalls()
        XCTAssertEqual(calls.count, 1, "\(calls)")
        XCTAssertTrue(calls.allSatisfy { $0.contains("forceDirectPlay:true") }, "\(calls)")
        XCTAssertTrue(calls.allSatisfy { $0.contains("maxBitrate:nil") && $0.contains("maxWidth:nil") }, "\(calls)")
        XCTAssertNil(harness.viewModel.activeBitrateCap)
        XCTAssertEqual(harness.viewModel.qualityStatusLabel, "Original")
    }

    /// With no Settings cap, Auto would re-ask this 60 Mbps source at a
    /// lighter 1080p over the 10 Mbps Wi-Fi link; Original must not.
    @MainActor
    func testOriginalSkipsAutosConstrainedRetry() async throws {
        let harness = try await makeOriginalHarness(settingsCap: 0)
        try? await harness.viewModel.setupPlayer(for: harness.item)
        let calls = await harness.playbackInfoCalls()
        XCTAssertEqual(calls.count, 1, "\(calls)")
        XCTAssertTrue(calls.allSatisfy { $0.contains("maxBitrate:nil") && $0.contains("forceDirectPlay:true") }, "\(calls)")
    }

    /// Picking Original mid-play must rebuild as direct play, not as the
    /// forced transcode a capped tier gets (which would be uncapped here).
    @MainActor
    func testPickingOriginalRebuildsAsDirectPlayNotATranscode() async throws {
        let harness = try await makeOriginalHarness(settingsCap: 0)
        harness.viewModel.selectedQuality = .auto
        harness.viewModel.currentItem = harness.item
        await harness.viewModel.changeQuality(.original)
        let calls = await harness.playbackInfoCalls()
        let last = try XCTUnwrap(calls.last)
        XCTAssertTrue(last.contains("forceDirectPlay:true"), last)
        XCTAssertTrue(last.contains("forceTranscode:false"), last)
        XCTAssertTrue(last.contains("engine:mpv"), last)
    }

    /// Original is mpv's: a play on AVPlayer (an engine fallback, or the
    /// Apple setting) goes back to Auto, so the Apple menu shows its ✓ and
    /// AVPlayer isn't forced to direct play.
    @MainActor
    func testOriginalOnAVPlayerFallsBackToAuto() async throws {
        let harness = try await makeOriginalHarness(settingsCap: 0)
        harness.viewModel.mpvAvailable = false
        try? await harness.viewModel.setupPlayer(for: harness.item)
        let calls = await harness.playbackInfoCalls()
        XCTAssertEqual(harness.viewModel.selectedQuality, .auto)
        XCTAssertTrue(calls.allSatisfy { $0.contains("engine:avFoundation") && $0.contains("forceDirectPlay:false") }, "\(calls)")
    }

    /// Recovery always transcodes; on Original it takes Auto's path rather
    /// than an uncapped transcode.
    @MainActor
    func testRecoveryOnOriginalTakesAutosPath() async {
        var requests: [Int?] = []
        let viewModel = PlayerViewModel(client: JellyfinClient(), recoverySetup: { _, bitrate, _, _ in
            requests.append(bitrate)
        })
        viewModel.currentItem = BaseItemDto(
            id: "episode-1", name: "Test", type: .episode,
            seriesName: nil, seriesId: nil, seasonId: nil, parentId: nil,
            indexNumber: nil, parentIndexNumber: nil, overview: nil,
            runTimeTicks: nil, userData: nil, imageTags: nil,
            backdropImageTags: nil, parentBackdropImageTags: nil,
            primaryImageAspectRatio: nil, mediaType: nil, libraryName: nil, productionYear: nil,
            communityRating: nil, officialRating: nil, genres: nil,
            taglines: nil, people: nil, criticRating: nil,
            premiereDate: nil, chapters: nil, path: nil, remoteTrailers: nil, localTrailerCount: nil, mediaStreams: nil
        )
        viewModel.selectedQuality = .original
        await viewModel.attemptPlaybackRecovery(
            reason: PlayerViewModel.stallRecoveryReason, itemID: "episode-1", attempt: viewModel.playbackAttempt
        )
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(viewModel.selectedQuality, .auto)
        viewModel.clearPlaybackNotice()
    }

    private struct OriginalHarness {
        let viewModel: PlayerViewModel
        let fake: FakeMediaServerClient
        let item: BaseItemDto

        func playbackInfoCalls() async -> [String] {
            await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        }
    }

    /// A 60 Mbps 4K source on a remote 10 Mbps Wi-Fi link, Original picked,
    /// the Player setting on mpv.
    @MainActor
    private func makeOriginalHarness(settingsCap: Int) async throws -> OriginalHarness {
        setPlayerEngine(.mpv)
        let savedCap = PlaybackSettings.shared.maxBitrate
        PlaybackSettings.shared.maxBitrate = settingsCap
        addTeardownBlock { @MainActor in PlaybackSettings.shared.maxBitrate = savedCap }
        let source = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
            {"Id":"movie-1","Container":"mkv","Bitrate":60000000,"SupportsDirectPlay":true,
             "TranscodingUrl":"/videos/movie-1/master.m3u8","MediaStreams":[
             {"Type":"Video","Index":0,"Width":3840,"VideoRangeType":"SDR"},
             {"Type":"Audio","Index":1,"Language":"eng","IsDefault":true}]}
            """#.utf8))
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"""
            {"Id":"movie-1","Name":"m","Type":"Movie","MediaStreams":[
             {"Type":"Video","Index":0,"Width":3840,"VideoRangeType":"SDR"},
             {"Type":"Audio","Index":1,"Language":"eng","IsDefault":true}]}
            """#.utf8))
        let fake = FakeMediaServerClient(kind: .jellyfin)
        await fake.configure {
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "s")
            $0.playbackURL = URL(fileURLWithPath: "/nonexistent/sashimi-original.mkv")
            $0.bandwidth = JellyfinClient.BandwidthStatus(
                measuredBitrate: 10_000_000, cap: 10_000_000, isLocalServer: false, isWired: false
            )
        }
        let viewModel = PlayerViewModel(client: fake, reporter: ChannelPlaybackReporter())
        viewModel.makePlaybackEngine = { FakePlaybackEngine(kind: $0) }
        viewModel.mpvAvailable = true
        viewModel.displaySupportsDolbyVision = { false }
        viewModel.selectedQuality = .original
        return OriginalHarness(viewModel: viewModel, fake: fake, item: item)
    }
}
