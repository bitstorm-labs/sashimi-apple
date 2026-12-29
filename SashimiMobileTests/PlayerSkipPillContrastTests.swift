import SwiftUI
import XCTest
@testable import SashimiMobile

/// The Skip pill as the iPhone, iPad and Mac player draws it: on Plex gold its
/// text is dark, on Jellyfin purple it is white, and either reads at 4.5:1.
@MainActor
final class PlayerSkipPillContrastTests: XCTestCase {
    override func tearDown() async throws {
        ServerAccent.testSession = nil
        try await super.tearDown()
    }

    func testThePlayersPillHasNoWhiteTextOnPlexGold() throws {
        try useServer(.plex)
        XCTAssertEqual(try whitePixelsInPlayer(), 0)
    }

    func testThePlayersPillKeepsWhiteTextOnJellyfin() throws {
        try useServer(.jellyfin)
        XCTAssertGreaterThan(try whitePixelsInPlayer(), 50)
    }

    /// The time left, over the finished part of the fill, idle on gold and
    /// pressed on either accent.
    func testTheTimeLeftReadsOnTheSolidFill() {
        for (kind, highlighted) in [(ServerKind.jellyfin, true), (.plex, true), (.plex, false)] {
            let text = ServerAccent.foreground(for: kind)
            let opacity = SkipSegmentPill.timeOpacity(highlighted: highlighted, foreground: text)
            let fill = components(ServerAccent.color(for: kind))
            let drawn = zip(components(text), fill).map { $0 * opacity + $1 * (1 - opacity) }
            let pair = [luminance(drawn), luminance(fill)].sorted()
            XCTAssertGreaterThanOrEqual((pair[1] + 0.05) / (pair[0] + 0.05), 4.5, "\(kind), pressed \(highlighted)")
        }
    }

    // MARK: Helpers

    private func useServer(_ kind: ServerKind) throws {
        let server = ServerConfig(
            id: "skip", name: "Stub", url: try XCTUnwrap(URL(string: "https://stub.test")),
            username: "me", userId: "u1", kind: kind
        )
        ServerAccent.testSession = SessionManager(
            restoreOnLaunch: false, initialServers: [server],
            initialActiveServerId: server.id, initialDefaultServerId: server.id
        )
    }

    /// The real overlay with its controls hidden, so the pill is all it draws.
    private func whitePixelsInPlayer() throws -> Int {
        let item = try JSONDecoder().decode(
            BaseItemDto.self, from: Data(#"{"Id":"m1","Name":"Lighthouse","Type":"Movie"}"#.utf8)
        )
        let viewModel = PlayerViewModel()
        viewModel.currentSegment = MediaSegmentDto(id: "intro", type: .intro, startSeconds: 0, endSeconds: 90)
        viewModel.showingSkipButton = true
        let overlay = MobilePlayerOverlay(
            viewModel: viewModel, viewModes: VideoViewModeStore(), pictureInPicture: PictureInPictureModel(),
            item: item, isOffline: true, showsEpisodeNavigation: false, layout: .phone,
            isVisible: .constant(false), playbackSpeed: .constant(1), onInteract: {}, onClose: {}
        )
        .frame(width: 852, height: 393)
        let renderer = ImageRenderer(content: overlay)
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // A render with no pill in it would pass for having no white text.
        XCTAssertTrue(stride(from: 3, to: bytes.count, by: 4).contains { bytes[$0] > 235 }, "no pill was drawn")
        return stride(from: 0, to: bytes.count, by: 4).filter { index in
            (0..<4).allSatisfy { bytes[index + $0] > 235 }
        }.count
    }

    private func components(_ color: Color) -> [Double] {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return [Double(red), Double(green), Double(blue)]
    }

    private func luminance(_ components: [Double]) -> Double {
        let linear = components.map { $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }
}
