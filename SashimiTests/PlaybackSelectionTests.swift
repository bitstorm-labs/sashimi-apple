import XCTest
@testable import Sashimi

final class PlaybackSelectionTests: XCTestCase {
    // MARK: - Helpers

    private func subtitleStream(
        language: String?,
        index: Int?,
        isDefault: Bool? = nil,
        isExternal: Bool? = nil,
        displayTitle: String? = nil
    ) -> MediaStream {
        MediaStream(
            type: "Subtitle",
            codec: "subrip",
            language: language,
            displayTitle: displayTitle ?? language,
            title: nil,
            height: nil,
            width: nil,
            channels: nil,
            index: index,
            isDefault: isDefault,
            isExternal: isExternal,
            isForced: nil,
            videoRangeType: nil,
            bitRate: nil,
            deliveryUrl: nil,
            deliveryMethod: nil
        )
    }

    // MARK: - effectiveMaxBitrate

    func testSessionOverrideWinsOverSettings() {
        XCTAssertEqual(
            PlaybackSelection.effectiveMaxBitrate(sessionOverride: 8_000_000, settingsMaxBitrate: 20_000_000),
            8_000_000
        )
    }

    func testSettingsBitrateUsedWithoutOverride() {
        XCTAssertEqual(
            PlaybackSelection.effectiveMaxBitrate(sessionOverride: nil, settingsMaxBitrate: 20_000_000),
            20_000_000
        )
    }

    func testAutoSettingsBitrateMeansNoCap() {
        XCTAssertNil(PlaybackSelection.effectiveMaxBitrate(sessionOverride: nil, settingsMaxBitrate: 0))
    }

    // MARK: - autoBitrateCap

    func testUnmeasuredLocalServerGetsOptimisticCap() {
        // The bug: a failed probe looked identical to a slow link, so a 24.9
        // Mbps 4K source on a gigabit LAN was capped at 20 Mbps and re-encoded.
        let cap = PlaybackSelection.autoBitrateCap(measuredBitrate: nil, isLocalServer: true, isMeteredNetwork: false)
        XCTAssertEqual(cap, PlaybackSelection.unmeasuredLocalBitrateCap)
        XCTAssertGreaterThan(cap, 24_879_906)
    }

    func testUnmeasuredDefaultOnAMeteredNetworkIsA480pBitrate() {
        // #586: the old 20 Mbps remote guess handed a slow remote iPad on
        // cellular 7-10 Mbps streams that stalled and restarted.
        let cap = PlaybackSelection.autoBitrateCap(measuredBitrate: nil, isLocalServer: false, isMeteredNetwork: true)
        XCTAssertEqual(cap, 4_000_000)
        XCTAssertEqual(PlaybackSelection.autoMaxWidth(forBitrateCap: cap), 854)
    }

    func testMeteredNetworkIsCautiousEvenToALANAddress() {
        // A VPN over cellular to a 192.168 server still spends the viewer's data.
        XCTAssertEqual(
            PlaybackSelection.autoBitrateCap(measuredBitrate: nil, isLocalServer: true, isMeteredNetwork: true),
            PlaybackSelection.unmeasuredMeteredBitrateCap
        )
    }

    // MARK: - Unmeasured default follows the device's network (#631)

    func testPublicHostnameOnAnUnmeteredNetworkGetsTheHomeDefault() {
        // The living-room Apple TV reaches its home server through the public
        // domain (reverse proxy, hairpin NAT). It was handed the cellular 4
        // Mbps default and played a 9.75 Mbps 1080p episode at 854x480.
        let cap = PlaybackSelection.autoBitrateCap(measuredBitrate: nil, isLocalServer: false, isMeteredNetwork: false)
        XCTAssertEqual(cap, 20_000_000)
        XCTAssertEqual(PlaybackSelection.autoMaxWidth(forBitrateCap: cap), 1920)
        XCTAssertGreaterThan(cap, 9_750_000, "a 9.75 Mbps 1080p source must not be forced to transcode")
    }

    func testMeasurementBeatsEveryDefault() {
        for metered in [false, true] {
            for local in [false, true] {
                XCTAssertEqual(
                    PlaybackSelection.autoBitrateCap(measuredBitrate: 40_000_000, isLocalServer: local, isMeteredNetwork: metered),
                    34_000_000
                )
            }
        }
    }

    func testMeasuredSlowLinkIsNotRaisedToThreeMbps() {
        // A 1.5 Mbps link was asked for 3 Mbps (the old floor): twice what it
        // can carry. It now gets its measurement with headroom.
        XCTAssertEqual(PlaybackSelection.autoBitrateCap(measuredBitrate: 1_500_000, isLocalServer: false, isMeteredNetwork: false), 1_275_000)
        XCTAssertEqual(PlaybackSelection.minimumMeasuredBitrateCap, 720_000)
    }

    func testMeasuredBitrateKeepsHeadroom() {
        XCTAssertEqual(
            PlaybackSelection.autoBitrateCap(measuredBitrate: 40_000_000, isLocalServer: true, isMeteredNetwork: false),
            34_000_000
        )
    }

    func testMeasuredSlowLinkIsHonoredOnALocalServer() {
        // A measurement is evidence; a LAN server does not override it.
        XCTAssertEqual(
            PlaybackSelection.autoBitrateCap(measuredBitrate: 10_000_000, isLocalServer: true, isMeteredNetwork: false),
            8_500_000
        )
    }

    func testMeasuredBitrateIsClampedBothWays() {
        XCTAssertEqual(
            PlaybackSelection.autoBitrateCap(measuredBitrate: 500_000, isLocalServer: false, isMeteredNetwork: false),
            PlaybackSelection.minimumMeasuredBitrateCap
        )
        XCTAssertEqual(
            PlaybackSelection.autoBitrateCap(measuredBitrate: 1_000_000_000, isLocalServer: false, isMeteredNetwork: false),
            PlaybackSelection.maximumMeasuredBitrateCap
        )
    }

    func testNonPositiveMeasurementIsTreatedAsNoMeasurement() {
        XCTAssertEqual(
            PlaybackSelection.autoBitrateCap(measuredBitrate: 0, isLocalServer: true, isMeteredNetwork: false),
            PlaybackSelection.unmeasuredLocalBitrateCap
        )
    }

    // MARK: - autoMaxWidth

    func testHighCapDoesNotConstrainWidth() {
        // 4K must stay 4K when the link can carry it — this is the path a LAN
        // client takes, and it must not start downscaling.
        XCTAssertNil(PlaybackSelection.autoMaxWidth(forBitrateCap: 100_000_000))
        XCTAssertNil(PlaybackSelection.autoMaxWidth(forBitrateCap: 25_000_000))
    }

    func testLowCapsPickAResolutionTheCapCanCarry() {
        // Without a width the server re-encodes at source resolution, so a
        // capped 4K stream was re-encoded at full 4K.
        XCTAssertEqual(PlaybackSelection.autoMaxWidth(forBitrateCap: 20_000_000), 1920)
        XCTAssertEqual(PlaybackSelection.autoMaxWidth(forBitrateCap: 8_000_000), 1280)
        XCTAssertEqual(PlaybackSelection.autoMaxWidth(forBitrateCap: 3_000_000), 854)
        XCTAssertEqual(PlaybackSelection.autoMaxWidth(forBitrateCap: 2_000_000), 854)
        XCTAssertEqual(PlaybackSelection.autoMaxWidth(forBitrateCap: 720_000), 640)
    }

    // MARK: - constrainedAutoOverride

    func testConstrainedLinkKeeps4KAtSmoothBitrate() {
        // The bedroom Wi-Fi case: cap ~61 Mbps under a 68.8 Mbps 4K remux. Keep
        // 4K (like Roku) but cap the transcode to a light, smooth bitrate — a
        // 66 Mbps 4K re-encode OOMs/stutters.
        let override = PlaybackSelection.constrainedAutoOverride(cap: 61_000_000, sourceBitrate: 68_818_483, isWired: false)
        XCTAssertEqual(override?.maxWidth, 3840)
        XCTAssertEqual(override?.maxBitrate, PlaybackSelection.smooth4KBitrate)
    }

    func testConstrainedBitrateNeverExceedsTheCap() {
        // A mid Wi-Fi link under both the source and the smooth-4K ceiling keeps
        // 4K but is capped to the link.
        let override = PlaybackSelection.constrainedAutoOverride(cap: 18_000_000, sourceBitrate: 40_000_000, isWired: false)
        XCTAssertEqual(override?.maxWidth, 3840)
        XCTAssertEqual(override?.maxBitrate, 18_000_000)
    }

    func testSlowLinkDropsTo1080p() {
        // Below the 4K floor a 4K encode would be blocky, so spend the bits on
        // 1080p instead.
        let override = PlaybackSelection.constrainedAutoOverride(cap: 9_000_000, sourceBitrate: 40_000_000, isWired: false)
        XCTAssertEqual(override?.maxWidth, 1920)
        XCTAssertEqual(override?.maxBitrate, 8_000_000)
    }

    func testVerySlowLinkIsNotAskedForA1080pEncode() {
        // 1080p at 2 Mbps is a blocky picture; take the width the bitrate carries.
        let override = PlaybackSelection.constrainedAutoOverride(cap: 2_000_000, sourceBitrate: 10_000_000, isWired: false)
        XCTAssertEqual(override?.maxWidth, 854)
        XCTAssertEqual(override?.maxBitrate, 2_000_000)
        let floor = PlaybackSelection.constrainedAutoOverride(cap: 720_000, sourceBitrate: 10_000_000, isWired: false)
        XCTAssertEqual(floor?.maxWidth, 640)
    }

    // MARK: - autoReencodeOverride (audit F6)

    func testReencodeForCodecReasonsGetsTheWidthTheCapCarries() {
        // An AV1 4K source under a 4 Mbps remote cap: the cap covers the
        // bitrate, but the video is re-encoded — at 854, not at 4K.
        let override = PlaybackSelection.autoReencodeOverride(
            cap: 4_000_000, sourceWidth: 3840, reencodesVideo: PlaybackSelection.reencodesVideo(["VideoCodecNotSupported"]))
        XCTAssertEqual(override?.maxWidth, 854)
        XCTAssertEqual(override?.maxBitrate, 4_000_000)
    }

    func testRemuxKeepsTheSourceResolution() {
        // Container/audio-only reasons copy the video: no width condition, or
        // a 4K HEVC MKV that fits the link would be needlessly re-encoded.
        XCTAssertNil(PlaybackSelection.autoReencodeOverride(
            cap: 20_000_000, sourceWidth: 3840, reencodesVideo: PlaybackSelection.reencodesVideo(["ContainerNotSupported", "AudioCodecNotSupported"])))
    }

    func testFastCapNeedsNoDownscale() {
        XCTAssertNil(PlaybackSelection.autoReencodeOverride(
            cap: 40_000_000, sourceWidth: 3840, reencodesVideo: PlaybackSelection.reencodesVideo(["VideoCodecNotSupported"])))
        XCTAssertNil(PlaybackSelection.autoReencodeOverride(
            cap: 4_000_000, sourceWidth: 640, reencodesVideo: PlaybackSelection.reencodesVideo(["VideoCodecNotSupported"])))
    }

    func testWirelessNeverCopiesHeavy4KEvenWhenProbeReadsHigh() {
        // The Living Room bug: the burst probe over-reads Wi-Fi's peak (here
        // 90 Mbps) above the 68.8 Mbps source, so the old rule (cap >= source)
        // let the server copy it — and Wi-Fi stalled on the VBR peaks. The
        // wireless ceiling now forces a smooth 24 Mbps 4K transcode instead.
        let override = PlaybackSelection.constrainedAutoOverride(cap: 90_000_000, sourceBitrate: 68_818_483, isWired: false)
        XCTAssertEqual(override?.maxWidth, 3840)
        XCTAssertEqual(override?.maxBitrate, PlaybackSelection.smooth4KBitrate)
    }

    func testWiredCopiesHeavy4KNatively() {
        // Ethernet can carry what it measured, so a heavy 4K source above the
        // smooth ceiling is left untouched and stream-copied native.
        XCTAssertNil(PlaybackSelection.constrainedAutoOverride(cap: 90_000_000, sourceBitrate: 68_818_483, isWired: true))
        XCTAssertNil(PlaybackSelection.constrainedAutoOverride(cap: 68_818_483, sourceBitrate: 68_818_483, isWired: true))
    }

    func testWirelessLinkThatProvedItselfCopiesHeavy4K() {
        // The Bedroom Apple TV's player downloaded at ~378 Mbps; a 44 Mbps 4K
        // film was still re-encoded to 24 Mbps by the blanket clamp. Half the
        // remembered rate (189 Mbps) covers it: copy it untouched.
        XCTAssertNil(PlaybackSelection.constrainedAutoOverride(
            cap: 100_000_000, sourceBitrate: 44_268_472, isWired: false, sustainedBitrate: 378_085_836))
    }

    func testWirelessRememberedRateStillNeedsDoubleTheSource() {
        // The Living Room case with a memory: a link that sustained 90 Mbps
        // can't take a 68.8 Mbps remux's peaks (ceiling 45 Mbps), so it keeps
        // getting the smooth 24 Mbps 4K encode.
        let override = PlaybackSelection.constrainedAutoOverride(
            cap: 90_000_000, sourceBitrate: 68_818_483, isWired: false, sustainedBitrate: 90_000_000)
        XCTAssertEqual(override?.maxWidth, 3840)
        XCTAssertEqual(override?.maxBitrate, PlaybackSelection.smooth4KBitrate)
    }

    func testWirelessSlowMemoryLowersTheCeiling() {
        // A link remembered at 20 Mbps (ceiling 10 Mbps) is below the keep-4K
        // floor: a 30 Mbps source gets a 1080p encode, not a 24 Mbps 4K one.
        let override = PlaybackSelection.constrainedAutoOverride(
            cap: 100_000_000, sourceBitrate: 30_000_000, isWired: false, sustainedBitrate: 20_000_000)
        XCTAssertEqual(override?.maxWidth, 1920)
        XCTAssertEqual(override?.maxBitrate, 8_000_000)
    }

    func testWirelessCeilingNeverExceedsTheCap() {
        XCTAssertEqual(PlaybackSelection.wirelessCeiling(cap: 50_000_000, sustainedBitrate: 400_000_000), 50_000_000)
        XCTAssertEqual(PlaybackSelection.wirelessCeiling(cap: 50_000_000, sustainedBitrate: nil), PlaybackSelection.smooth4KBitrate)
        XCTAssertEqual(PlaybackSelection.wirelessCeiling(cap: 50_000_000, sustainedBitrate: 0), PlaybackSelection.smooth4KBitrate)
    }

    private func upgradeContext(
        sustained: Int? = 378_000_000, active: Int? = 24_000_000, source: Int? = 44_268_472
    ) -> PlaybackSelection.SustainedUpgradeContext {
        PlaybackSelection.SustainedUpgradeContext(
            isAuto: true, isWired: false, autoCap: 100_000_000, activeCap: active, sourceBitrate: source,
            sustainedBitrate: sustained, isTranscoding: true, isBusy: false, secondsSinceRecovery: nil,
            secondsSinceQualityChange: nil, failedUpgrades: 0)
    }

    func testOnlyCopiedVideoReadingsMeasureTheLink() {
        // #717: direct play and a remux deliver the file's own video, so a
        // reading is the link's rate.
        XCTAssertTrue(PlaybackSelection.readingsMeasureLink(
            isTranscode: false, reencodesVideo: PlaybackSelection.reencodesVideo(nil), carriesSubtitleInStream: false, allowVideoStreamCopy: true))
        XCTAssertTrue(PlaybackSelection.readingsMeasureLink(
            isTranscode: true, reencodesVideo: PlaybackSelection.reencodesVideo(["ContainerNotSupported", "AudioCodecNotSupported"]),
            carriesSubtitleInStream: false, allowVideoStreamCopy: true))
        // A re-encode, a burn-in or a copy-disallowed rebuild is encoder-paced.
        XCTAssertFalse(PlaybackSelection.readingsMeasureLink(
            isTranscode: true, reencodesVideo: PlaybackSelection.reencodesVideo(["VideoCodecNotSupported"]),
            carriesSubtitleInStream: false, allowVideoStreamCopy: true))
        XCTAssertFalse(PlaybackSelection.readingsMeasureLink(
            isTranscode: true, reencodesVideo: PlaybackSelection.reencodesVideo(["ContainerBitrateExceedsLimit"]),
            carriesSubtitleInStream: false, allowVideoStreamCopy: true))
        XCTAssertFalse(PlaybackSelection.readingsMeasureLink(
            isTranscode: true, reencodesVideo: PlaybackSelection.reencodesVideo(["SubtitleCodecNotSupported"]),
            carriesSubtitleInStream: true, allowVideoStreamCopy: true))
        XCTAssertFalse(PlaybackSelection.readingsMeasureLink(
            isTranscode: true, reencodesVideo: PlaybackSelection.reencodesVideo(["ContainerNotSupported"]),
            carriesSubtitleInStream: false, allowVideoStreamCopy: false))
    }

    func testHeldDownWifiStreamUpgradesOnceTheLinkProvesItself() {
        // 300 on the Bedroom Apple TV: started on the 24 Mbps clamp; playback
        // reads ~378 Mbps, so the 44 Mbps source now fits -- rebuild to copy.
        XCTAssertEqual(PlaybackSelection.sustainedUpgrade(upgradeContext()), .now)
    }

    func testAStepDownRecoversWhenTheLinkDoes() {
        // A stall dropped Auto to 1080p at 8 Mbps; the link has since read
        // 60 Mbps (ceiling 30): twice the cap, so step back up -- partway,
        // since the 44 Mbps source still doesn't fit.
        var context = upgradeContext(sustained: 60_000_000, active: 8_000_000)
        context.secondsSinceQualityChange = 300
        XCTAssertEqual(PlaybackSelection.sustainedUpgrade(context), .now)
    }

    func testNoUpgradeWhenTheLinkHasNotProvedEnough() {
        // Ceiling 40 Mbps over a 24 Mbps stream: neither the source nor double.
        XCTAssertEqual(PlaybackSelection.sustainedUpgrade(upgradeContext(sustained: 80_000_000)), .none)
        XCTAssertEqual(PlaybackSelection.sustainedUpgrade(upgradeContext(sustained: nil)), .none)
    }

    func testNoUpgradeForAStreamNotHeldDown() {
        XCTAssertEqual(PlaybackSelection.sustainedUpgrade(upgradeContext(active: 100_000_000)), .none)
        XCTAssertEqual(PlaybackSelection.sustainedUpgrade(upgradeContext(source: nil)), .none)
    }

    func testUpgradesWaitOutTheCooldownWhichDoublesAfterEachFailedOne() {
        var context = upgradeContext()
        context.secondsSinceQualityChange = 30
        XCTAssertEqual(PlaybackSelection.sustainedUpgrade(context), .after(90))
        context.secondsSinceQualityChange = 130
        context.failedUpgrades = 1
        XCTAssertEqual(PlaybackSelection.sustainedUpgrade(context), .after(110), "240 s after one failed upgrade")
        context.secondsSinceQualityChange = 241
        XCTAssertEqual(PlaybackSelection.sustainedUpgrade(context), .now)
        XCTAssertEqual(PlaybackSelection.adaptiveCooldown(failedUpgrades: 99), PlaybackSelection.adaptiveCooldown(failedUpgrades: 5),
                       "the back-off stops growing")
    }

    func testUpgradeRespectsPicksAndRecoveries() {
        var context = upgradeContext(); context.isAuto = false
        XCTAssertEqual(PlaybackSelection.sustainedUpgrade(context), .none, "the viewer's quality pick stands")
        context = upgradeContext(); context.secondsSinceRecovery = 5
        XCTAssertEqual(PlaybackSelection.sustainedUpgrade(context), .after(10))
        context = upgradeContext(); context.isBusy = true
        XCTAssertEqual(PlaybackSelection.sustainedUpgrade(context), .after(PlaybackSelection.upwardRenegotiationRecoveryQuietPeriod))
    }

    func testWiredUpgradeUsesTheMeasuredRateDirectly() {
        var context = upgradeContext(sustained: 50_000_000)
        context.isWired = true
        XCTAssertEqual(PlaybackSelection.sustainedUpgrade(context), .now, "wired 50 Mbps carries the 44 Mbps source")
    }

    func testWirelessSafeSourceIsNotConstrained() {
        // A source already under the smooth-4K ceiling is Wi-Fi-safe: copy it
        // untouched rather than pointlessly transcoding.
        XCTAssertNil(PlaybackSelection.constrainedAutoOverride(cap: 30_000_000, sourceBitrate: 20_000_000, isWired: false))
    }

    func testUnknownSourceBitrateIsNotConstrained() {
        XCTAssertNil(PlaybackSelection.constrainedAutoOverride(cap: 20_000_000, sourceBitrate: nil, isWired: false))
        XCTAssertNil(PlaybackSelection.constrainedAutoOverride(cap: 20_000_000, sourceBitrate: 0, isWired: true))
    }

    // MARK: - isLocalServer

    func testPrivateAddressesAreLocal() {
        for host in ["192.168.86.151", "10.0.0.5", "172.16.4.2", "172.31.255.254", "127.0.0.1", "169.254.1.1"] {
            XCTAssertTrue(
                PlaybackSelection.isLocalServer(URL(string: "http://\(host):8096")),
                "\(host) should be treated as local"
            )
        }
    }

    func testLocalNamesAreLocal() {
        XCTAssertTrue(PlaybackSelection.isLocalServer(URL(string: "http://localhost:8096")))
        XCTAssertTrue(PlaybackSelection.isLocalServer(URL(string: "http://popcorn.local:8096")))
        XCTAssertTrue(PlaybackSelection.isLocalServer(URL(string: "http://popcorn:8096")))
        XCTAssertTrue(PlaybackSelection.isLocalServer(URL(string: "http://[::1]:8096")))
        XCTAssertTrue(PlaybackSelection.isLocalServer(URL(string: "http://[fd00::1]:8096")))
        // Numeric hosts in disguise are not LAN names (Roku's rule too).
        XCTAssertFalse(PlaybackSelection.isLocalServer(URL(string: "http://2130706433")))
        XCTAssertFalse(PlaybackSelection.isLocalServer(URL(string: "http://0x7f000001")))
    }

    func testPublicAddressesAreNotLocal() {
        for host in ["jellyfin.example.com", "8.8.8.8", "172.32.0.1", "192.169.0.1", "fc.example.com"] {
            XCTAssertFalse(
                PlaybackSelection.isLocalServer(URL(string: "https://\(host)")),
                "\(host) should be treated as remote"
            )
        }
        XCTAssertFalse(PlaybackSelection.isLocalServer(nil))
    }

    // MARK: - languagesMatch

    func testMatchesIso639TwoVsThreeLetterCodes() {
        XCTAssertTrue(PlaybackSelection.languagesMatch("eng", "en"))
        XCTAssertTrue(PlaybackSelection.languagesMatch("en", "eng"))
        XCTAssertTrue(PlaybackSelection.languagesMatch("spa", "es"))
        XCTAssertTrue(PlaybackSelection.languagesMatch("fra", "fr"))
        XCTAssertTrue(PlaybackSelection.languagesMatch("jpn", "ja"))
    }

    func testMatchIsCaseInsensitive() {
        XCTAssertTrue(PlaybackSelection.languagesMatch("ENG", "en"))
        XCTAssertTrue(PlaybackSelection.languagesMatch("En", "eN"))
    }

    func testDifferentLanguagesDoNotMatch() {
        XCTAssertFalse(PlaybackSelection.languagesMatch("eng", "es"))
        XCTAssertFalse(PlaybackSelection.languagesMatch("fra", "de"))
    }

    func testNilOrEmptyCodesNeverMatch() {
        XCTAssertFalse(PlaybackSelection.languagesMatch(nil, "en"))
        XCTAssertFalse(PlaybackSelection.languagesMatch("en", nil))
        XCTAssertFalse(PlaybackSelection.languagesMatch(nil, nil))
        XCTAssertFalse(PlaybackSelection.languagesMatch("", "en"))
        XCTAssertFalse(PlaybackSelection.languagesMatch("en", ""))
    }

    func testUnmappableCodesFallBackToLiteralComparison() {
        XCTAssertTrue(PlaybackSelection.languagesMatch("und", "UND"))
        XCTAssertFalse(PlaybackSelection.languagesMatch("und", "en"))
    }

    // MARK: - preferredSubtitleStream

    func testNoSubtitleWhenDisabled() {
        let streams = [subtitleStream(language: "eng", index: 1, isDefault: true)]
        XCTAssertNil(
            PlaybackSelection.preferredSubtitleStream(from: streams, preferredLanguage: "en", subtitlesEnabled: false)
        )
    }

    func testNoSubtitleWhenNoStreams() {
        XCTAssertNil(
            PlaybackSelection.preferredSubtitleStream(from: [], preferredLanguage: "en", subtitlesEnabled: true)
        )
    }

    func testPreferredLanguageWinsOverDefaultFlag() {
        let streams = [
            subtitleStream(language: "fre", index: 1, isDefault: true),
            subtitleStream(language: "eng", index: 2)
        ]
        let selected = PlaybackSelection.preferredSubtitleStream(
            from: streams,
            preferredLanguage: "en",
            subtitlesEnabled: true
        )
        XCTAssertEqual(selected?.index, 2)
    }

    func testFallsBackToDefaultFlaggedStreamWhenLanguageUnavailable() {
        let streams = [
            subtitleStream(language: "fre", index: 1),
            subtitleStream(language: "ger", index: 2, isDefault: true)
        ]
        let selected = PlaybackSelection.preferredSubtitleStream(
            from: streams,
            preferredLanguage: "ja",
            subtitlesEnabled: true
        )
        XCTAssertEqual(selected?.index, 2)
    }

    func testFallsBackToFirstStreamWithoutDefaultFlag() {
        let streams = [
            subtitleStream(language: "fre", index: 3),
            subtitleStream(language: "ger", index: 4)
        ]
        let selected = PlaybackSelection.preferredSubtitleStream(
            from: streams,
            preferredLanguage: "",
            subtitlesEnabled: true
        )
        XCTAssertEqual(selected?.index, 3)
    }

    // MARK: - matchingSubtitleStream

    func testMatchesByLanguageWhenIndexesShift() {
        // Same track, but the new media source numbers its streams differently
        let streams = [
            subtitleStream(language: "fre", index: 4),
            subtitleStream(language: "eng", index: 7)
        ]
        let match = PlaybackSelection.matchingSubtitleStream(
            in: streams,
            language: "eng",
            displayTitle: "eng",
            isExternal: false
        )
        XCTAssertEqual(match?.index, 7)
    }

    func testMatchesToleratesTwoVsThreeLetterLanguageCodes() {
        let streams = [subtitleStream(language: "eng", index: 3)]
        let match = PlaybackSelection.matchingSubtitleStream(
            in: streams,
            language: "en",
            displayTitle: nil,
            isExternal: false
        )
        XCTAssertEqual(match?.index, 3)
    }

    func testPrefersDisplayTitleMatchAmongSameLanguageStreams() {
        let streams = [
            subtitleStream(language: "eng", index: 2, displayTitle: "English"),
            subtitleStream(language: "eng", index: 3, displayTitle: "English (SDH)")
        ]
        let match = PlaybackSelection.matchingSubtitleStream(
            in: streams,
            language: "eng",
            displayTitle: "English (SDH)",
            isExternal: false
        )
        XCTAssertEqual(match?.index, 3)
    }

    func testPrefersMatchingExternalFlagWhenTitleDiffers() {
        let streams = [
            subtitleStream(language: "eng", index: 2, isExternal: false, displayTitle: "English (embedded)"),
            subtitleStream(language: "eng", index: 5, isExternal: true, displayTitle: "English (SRT)")
        ]
        let match = PlaybackSelection.matchingSubtitleStream(
            in: streams,
            language: "eng",
            displayTitle: "English",
            isExternal: true
        )
        XCTAssertEqual(match?.index, 5)
    }

    func testFallsBackToLanguageOnlyWhenExternalFlagDiffers() {
        let streams = [
            subtitleStream(language: "eng", index: 2, isExternal: false, displayTitle: "English")
        ]
        let match = PlaybackSelection.matchingSubtitleStream(
            in: streams,
            language: "eng",
            displayTitle: "English (SRT)",
            isExternal: true
        )
        XCTAssertEqual(match?.index, 2)
    }

    func testSkipsStreamsWithoutAnIndex() {
        // A stream with no index can't be addressed for playback — matching
        // it would previously collapse to index 0 and silently fail.
        let streams = [
            subtitleStream(language: "eng", index: nil),
            subtitleStream(language: "eng", index: 6)
        ]
        let match = PlaybackSelection.matchingSubtitleStream(
            in: streams,
            language: "eng",
            displayTitle: "eng",
            isExternal: false
        )
        XCTAssertEqual(match?.index, 6)
    }

    func testNoMatchWhenLanguageMissingFromNewSource() {
        let streams = [subtitleStream(language: "fre", index: 1)]
        XCTAssertNil(
            PlaybackSelection.matchingSubtitleStream(
                in: streams,
                language: "eng",
                displayTitle: "eng",
                isExternal: false
            )
        )
    }

    func testNoMatchForNilLanguagePreference() {
        let streams = [subtitleStream(language: "eng", index: 1)]
        XCTAssertNil(
            PlaybackSelection.matchingSubtitleStream(
                in: streams,
                language: nil,
                displayTitle: "Unknown",
                isExternal: false
            )
        )
    }

    // MARK: - preferredAudioOptionIndex

    func testAudioIndexMatchesPreferredLanguage() {
        // AVFoundation reports two-letter codes; the setting stores two-letter too
        let codes: [String?] = ["ja", "en", "es"]
        XCTAssertEqual(PlaybackSelection.preferredAudioOptionIndex(languageCodes: codes, preferredLanguage: "en"), 1)
    }

    func testAudioIndexNilWithoutPreference() {
        XCTAssertNil(PlaybackSelection.preferredAudioOptionIndex(languageCodes: ["en"], preferredLanguage: ""))
    }

    func testAudioIndexNilWhenNoMatch() {
        let codes: [String?] = ["ja", nil, "es"]
        XCTAssertNil(PlaybackSelection.preferredAudioOptionIndex(languageCodes: codes, preferredLanguage: "de"))
    }
}
