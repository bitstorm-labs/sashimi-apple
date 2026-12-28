import XCTest
@testable import Sashimi

/// The delivery chip and the line under the clock describe the title being
/// played, never the one before it (#1242).
@MainActor
final class PlayerStreamInfoStaleTests: XCTestCase {
    private func session(playing id: String) throws -> SessionInfoDto {
        try JSONDecoder().decode(SessionInfoDto.self, from: Data(#"""
        {"NowPlayingItem":{"Id":"\#(id)"},"PlayState":{"PlayMethod":"Transcode"},
         "TranscodingInfo":{"VideoCodec":"h264","AudioCodec":"aac","Width":1280,"Height":720,"Bitrate":4000000,
         "IsVideoDirect":false,"IsAudioDirect":false,"AudioChannels":2,"TranscodeReasons":["ContainerBitrateExceedsLimit"]}}
        """#.utf8))
    }

    private func viewModel(playing id: String, sessionOf sessionID: String) async throws -> PlayerViewModel {
        let client = FakeMediaServerClient(kind: .jellyfin)
        let session = try session(playing: sessionID)
        await client.configure { $0.ownSession = session }
        let viewModel = PlayerViewModel(client: client)
        viewModel.currentItem = try JSONDecoder().decode(
            BaseItemDto.self, from: Data(#"{"Id":"\#(id)","Name":"Lighthouse","Type":"Movie"}"#.utf8)
        )
        return viewModel
    }

    func testTheSessionOfThePreviousTitleIsIgnored() async throws {
        let viewModel = try await viewModel(playing: "now", sessionOf: "before")
        await viewModel.refreshStreamInfo()
        XCTAssertNil(viewModel.streamInfo)
    }

    /// The line under the clock has the resolution; the chip keeps the rest.
    func testTheChipLeavesTheResolutionToTheLineUnderTheClock() async throws {
        let viewModel = try await viewModel(playing: "now", sessionOf: "now")
        await viewModel.refreshStreamInfo()
        let info = try XCTUnwrap(viewModel.streamInfo)
        XCTAssertEqual(info.detail, "H264 4 Mbps")
        XCTAssertEqual(PlayerInfoText.chipText(for: info), "Converted → H264 4 Mbps (bitrate limit)")
    }
}
