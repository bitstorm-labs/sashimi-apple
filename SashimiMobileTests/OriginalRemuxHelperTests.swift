import XCTest
@testable import SashimiMobile

/// The Download button, the bulk menu and the manager's queue check all decide
/// "can Original be kept" through `canRemuxForDownload(_ info:)`.
final class OriginalRemuxHelperTests: XCTestCase {
    private func info(_ json: String) throws -> PlaybackInfoResponse {
        try JSONDecoder().decode(PlaybackInfoResponse.self, from: Data(json.utf8))
    }

    func testFirstSourceDecidesTheAnswer() throws {
        let playable = try info("""
        {"MediaSources": [
            {"Id": "a", "Container": "mkv", "MediaStreams": [
                {"Type": "Video", "Codec": "h264"}, {"Type": "Audio", "Codec": "aac"}]},
            {"Id": "b", "Container": "mkv", "MediaStreams": [
                {"Type": "Video", "Codec": "av1"}, {"Type": "Audio", "Codec": "aac"}]}]}
        """)
        XCTAssertTrue(DeviceMediaCompatibility.canRemuxForDownload(playable, deviceSupportsDolbyVision: false))

        let unplayable = try info("""
        {"MediaSources": [{"Id": "a", "Container": "mkv", "MediaStreams": [
            {"Type": "Video", "Codec": "av1"}, {"Type": "Audio", "Codec": "aac"}]}]}
        """)
        XCTAssertFalse(DeviceMediaCompatibility.canRemuxForDownload(unplayable, deviceSupportsDolbyVision: false))
    }

    func testNoSourcesFailsClosed() throws {
        XCTAssertFalse(DeviceMediaCompatibility.canRemuxForDownload(try info("{}"), deviceSupportsDolbyVision: false))
        XCTAssertFalse(DeviceMediaCompatibility.canRemuxForDownload(try info(#"{"MediaSources": []}"#), deviceSupportsDolbyVision: false))
    }
}
