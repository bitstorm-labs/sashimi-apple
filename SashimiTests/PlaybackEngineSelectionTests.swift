import XCTest
@testable import Sashimi

/// `PlaybackEngineSelection`: which engine plays a title, per the Player
/// setting, the title's video range and the display.
final class PlaybackEngineSelectionTests: XCTestCase {
    func testSelectionMatrix() {
        let cases: [Case] = [
            Case(.apple, "HDR10", false, .avFoundation), Case(.mpv, "DOVIWithHDR10", true, .mpv),
            Case(.automatic, "DOVIWithHDR10", true, .avFoundation), Case(.automatic, "DOVIWithHDR10", false, .mpv),
            Case(.automatic, "DOVI", false, .avFoundation), Case(.automatic, "DOVI", true, .avFoundation),
            Case(.automatic, "HDR10", true, .mpv), Case(.automatic, nil, false, .mpv), Case(.automatic, "SDR", false, .mpv)]
        for test in cases {
            XCTAssertEqual(PlaybackEngineSelection.engine(setting: test.setting, videoRangeType: test.range,
                displaySupportsDolbyVision: test.dolbyVisionDisplay, mpvAvailable: true, mpvRefusedThisPlay: false, isOffline: false),
                test.expected, "\(test.setting) \(test.range ?? "nil") dv=\(test.dolbyVisionDisplay)")
        }
        XCTAssertEqual(PlaybackEngineSelection.engine(setting: .mpv, videoRangeType: "SDR", displaySupportsDolbyVision: false,
            mpvAvailable: false, mpvRefusedThisPlay: false, isOffline: false), .avFoundation)
        XCTAssertEqual(PlaybackEngineSelection.engine(setting: .mpv, videoRangeType: "SDR", displaySupportsDolbyVision: false,
            mpvAvailable: true, mpvRefusedThisPlay: true, isOffline: false), .avFoundation)
    }

    func testOfflineAlwaysPlaysOnAVPlayer() {
        for setting in PlayerEngineSetting.allCases {
            XCTAssertEqual(PlaybackEngineSelection.engine(setting: setting, videoRangeType: "SDR", displaySupportsDolbyVision: false,
                mpvAvailable: true, mpvRefusedThisPlay: false, isOffline: true), .avFoundation, "\(setting)")
        }
    }

    func testDolbyVisionProfile5StaysOnAVPlayerUntilADeviceCheckPasses() {
        XCTAssertFalse(PlaybackEngineSelection.mpvRendersDolbyVisionProfile5)
    }

    func testSettingCopy() {
        XCTAssertEqual(PlayerEngineSetting.allCases.map(\.title), ["Automatic", "mpv", "Apple"])
        XCTAssertEqual(
            PlayerEngineSetting.automatic.summary,
            "Automatic plays most videos with mpv and uses Apple's player for Dolby Vision on TVs that support it."
        )
        for setting in PlayerEngineSetting.allCases {
            XCTAssertFalse(setting.summary.isEmpty, "\(setting)")
        }
    }

    func testVideoRangeTypeComesFromTheVideoStream() throws {
        let streams = try JSONDecoder().decode([MediaStream].self, from: Data(#"""
            [{"Type":"Audio","Index":1},{"Type":"Video","Index":0,"VideoRangeType":"DOVI"}]
            """#.utf8))
        XCTAssertEqual(PlaybackEngineSelection.videoRangeType(in: streams), "DOVI")
        XCTAssertNil(PlaybackEngineSelection.videoRangeType(in: nil))
        XCTAssertFalse(PlaybackEngineSelection.hasVideoStream(in: [streams[0]]))
        XCTAssertTrue(PlaybackEngineSelection.hasVideoStream(in: streams))
    }

    private struct Case {
        let setting: PlayerEngineSetting
        let range: String?
        let dolbyVisionDisplay: Bool
        let expected: PlaybackEngineKind

        init(_ setting: PlayerEngineSetting, _ range: String?, _ dolbyVisionDisplay: Bool, _ expected: PlaybackEngineKind) {
            self.setting = setting
            self.range = range
            self.dolbyVisionDisplay = dolbyVisionDisplay
            self.expected = expected
        }
    }
}
