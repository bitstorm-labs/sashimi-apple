import SwiftUI
import XCTest
@testable import Sashimi

/// The Skip pill on Plex gold draws its glyph, label and time in the accent's
/// text colour, focused or not (#942). Before, the unfocused label was white
/// on a half-transparent gold fill and the focused one was split at the fill
/// edge, so the glyph sat half white, half dark. Checked on rendered pixels:
/// no white text may be left inside the pill.
@MainActor
final class SkipSegmentPillContrastTests: XCTestCase {
    private let segment = MediaSegmentDto(id: "intro", type: .intro, startSeconds: 0, endSeconds: 90)

    private func whiteTextPixels(kind: ServerKind, highlighted: Bool) throws -> Int {
        let pill = SkipSegmentPill(
            countdown: SkipSegmentCountdown(segment: segment, current: 40),
            accent: ServerAccent.color(for: kind),
            foreground: ServerAccent.foreground(for: kind),
            metrics: .tv
        )
        .environment(\.skipPillHighlighted, highlighted)
        let renderer = ImageRenderer(content: pill)
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Inside the pill only: clear of the focus ring and the scaled edge.
        let insetX = Int(Double(width) * 0.12), insetY = Int(Double(height) * 0.25)
        var count = 0
        for y in insetY..<(height - insetY) {
            for x in insetX..<(width - insetX) {
                let index = (y * width + x) * 4
                if bytes[index] > 235, bytes[index + 1] > 235, bytes[index + 2] > 235, bytes[index + 3] > 235 { count += 1 }
            }
        }
        return count
    }

    func testPlexPillHasNoWhiteTextUnfocused() throws {
        XCTAssertEqual(try whiteTextPixels(kind: .plex, highlighted: false), 0)
    }

    func testPlexPillHasNoWhiteTextFocused() throws {
        XCTAssertEqual(try whiteTextPixels(kind: .plex, highlighted: true), 0)
    }

    /// Jellyfin's white label on its dark pill is unchanged.
    func testJellyfinPillKeepsItsWhiteText() throws {
        XCTAssertGreaterThan(try whiteTextPixels(kind: .jellyfin, highlighted: false), 100)
        XCTAssertGreaterThan(try whiteTextPixels(kind: .jellyfin, highlighted: true), 100)
    }
}
