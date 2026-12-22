import UIKit
import XCTest
@testable import SashimiMobile

/// The audio badges draw these on a near-black card. TrueHD's shipped black
/// with only half its lettering in white (#1103).
final class AudioLogoContrastTests: XCTestCase {
    func testEveryAudioLogoReadsOnTheDarkBadge() throws {
        for name in ["DolbyDigital", "DolbyDigitalPlus", "DolbyTrueHD", "DTS"] {
            let logo = try XCTUnwrap(UIImage(named: name), name)
            // A template is drawn in the badge's white, whatever its own colour.
            if logo.renderingMode == .alwaysTemplate { continue }
            XCTAssertLessThan(try darkShare(of: logo), 0.02, "\(name) has dark parts: make it a template image")
        }
    }

    /// The share of the logo's solid pixels too dark for the card.
    private func darkShare(of logo: UIImage) throws -> Double {
        let image = try XCTUnwrap(logo.cgImage)
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        let solid = stride(from: 0, to: pixels.count, by: 4).filter { pixels[$0 + 3] > 200 }
        XCTAssertFalse(solid.isEmpty)
        return Double(solid.filter { pixels[$0] < 128 }.count) / Double(max(solid.count, 1))
    }
}
