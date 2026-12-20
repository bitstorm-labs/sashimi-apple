import XCTest
@testable import Sashimi

/// Small service fixes from the services audit (#1004).
@MainActor
final class ServiceMiscFixesTests: XCTestCase {
    // MARK: redactIPs

    func testVersionsInTheDashboardAreNotMangled() {
        XCTAssertEqual(ServerDashboardLogic.redactIPs("Jellyfin v10.11.5.0 started"), "Jellyfin v10.11.5.0 started")
        XCTAssertEqual(ServerDashboardLogic.redactIPs("Version 10.11.5.0"), "Version 10.11.5.0")
        XCTAssertEqual(ServerDashboardLogic.redactIPs("version: 10.11.5.0"), "version: 10.11.5.0")
    }

    func testOnlyValidOctetsAreAddresses() {
        XCTAssertEqual(ServerDashboardLogic.redactIPs("build 1.2.3.999"), "build 1.2.3.999")
        XCTAssertEqual(ServerDashboardLogic.redactIPs("1.2.3.4.5"), "1.2.3.4.5", "five parts is not an address")
    }

    func testAddressesNextToOtherWordsAreStillRedacted() {
        XCTAssertEqual(ServerDashboardLogic.redactIPs("dev 10.0.0.7 and 185.220.101.4"), "dev 10.x.x.x and 185.x.x.x")
        XCTAssertEqual(ServerDashboardLogic.redactIPs("IP address: 185.220.101.4"), "IP address: 185.x.x.x")
    }

    // MARK: Settings sync

    func testAnUnknownSyncKeyIsSkippedNotACrash() {
        XCTAssertNil(SettingsSyncBinding.binding("noSuchSetting", .bool(true)))
        XCTAssertNotNil(SettingsSyncBinding.binding("autoSkipIntro", .bool(false)))
    }

    // MARK: Subtitle cue lookup

    private func cue(_ start: Double, _ end: Double) -> SubtitleCue {
        SubtitleCue(startTime: start, endTime: end, text: "\(start)")
    }

    func testTheCueLookupFindsTheCueShowingAtATime() {
        let cues = [cue(1, 2), cue(3, 5), cue(6, 7)]
        XCTAssertNil(SubtitleManager.activeCue(at: 0.5, in: cues))
        XCTAssertEqual(SubtitleManager.activeCue(at: 1, in: cues)?.startTime, 1)
        XCTAssertNil(SubtitleManager.activeCue(at: 2, in: cues), "a cue ends before its end time")
        XCTAssertEqual(SubtitleManager.activeCue(at: 4.9, in: cues)?.startTime, 3)
        XCTAssertNil(SubtitleManager.activeCue(at: 5.5, in: cues))
        XCTAssertEqual(SubtitleManager.activeCue(at: 6.5, in: cues)?.startTime, 6)
        XCTAssertNil(SubtitleManager.activeCue(at: 9, in: cues))
        XCTAssertNil(SubtitleManager.activeCue(at: 1, in: []))
    }

    /// Overlaps (two lines on screen) resolve to the earlier cue, as the
    /// linear `first` scan did.
    func testOverlappingCuesResolveToTheEarlierOne() {
        let cues = [cue(1, 10), cue(2, 4), cue(3, 5)]
        XCTAssertEqual(SubtitleManager.activeCue(at: 3.5, in: cues)?.startTime, 1)
        XCTAssertEqual(SubtitleManager.activeCue(at: 4.5, in: cues)?.startTime, 1)
    }

    func testTheCueLookupAgreesWithALinearScanOverManyCues() {
        let cues = (0..<5000).map { cue(Double($0) * 2, Double($0) * 2 + 1.5) }
        for time in stride(from: 0.0, to: 10_000.0, by: 7.3) {
            let linear = cues.first { time >= $0.startTime && time < $0.endTime }
            XCTAssertEqual(SubtitleManager.activeCue(at: time, in: cues)?.id, linear?.id, "t=\(time)")
        }
    }

    /// A 100 s sign with 30 short cues starting inside it: a fixed look-back
    /// window misses the sign once more than a few cues sit in front of it.
    func testALongCueStaysActiveUnderManyShortOnes() {
        var cues = [cue(0, 100)]
        cues += (0..<30).map { cue(Double($0) * 2 + 1, Double($0) * 2 + 1.5) }
        XCTAssertEqual(SubtitleManager.activeCue(at: 90, in: cues)?.startTime, 0)
        XCTAssertEqual(SubtitleManager.activeCue(at: 3.2, in: cues)?.startTime, 0,
                       "the earliest-starting active cue wins, as `first` did")
        XCTAssertNil(SubtitleManager.activeCue(at: 100, in: cues))
    }
}
