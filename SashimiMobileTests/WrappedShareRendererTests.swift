import SwiftUI
import XCTest
@testable import SashimiMobile

/// The shared Wrapped image, and the story's touch and pause rules.
final class WrappedShareRendererTests: XCTestCase {
    // A copy of SashimiTests' `WrappedFixtures.fullJSON` (this target can't see it).
    private static let fullJSON = """
    {"year":2026,"window":{"opens":"2026-12-01","closes":"2027-01-07","open":true},"preview":false,
    "eligible":true,"since":"2026-01-26","totalSeconds":2840400,"episodes":2237,"movies":20,
    "showOfYear":{"id":"s1","name":"Doctor Who","seconds":252000,"episodes":214},
    "topShows":[{"id":"s1","name":"Doctor Who","seconds":252000},
    {"id":"s2","name":"Bluey","seconds":180000},
    {"id":null,"name":"Taskmaster","seconds":120000},
    {"id":"s4","name":"Star Trek","seconds":90000},
    {"id":"s5","name":"Bewitched","seconds":60000}],
    "movieOfYear":{"id":null,"name":"The King's Speech","plays":11},
    "topGenre":"Drama","viewerType":"night_owl","peakHour":22,
    "biggestDay":{"date":"2026-08-09","seconds":25200},"longestStreakDays":23}
    """

    private var fixture: Wrapped {
        get throws { try JSONDecoder().decode(Wrapped.self, from: Data(Self.fullJSON.utf8)) }
    }

    @MainActor func testShareImageIsRenderedAtExportSize() throws {
        let image = try XCTUnwrap(WrappedShareRenderer.image(wrapped: fixture))
        XCTAssertEqual(image.size.width * image.scale, 1170)
        XCTAssertEqual(image.size.height * image.scale, 2079)
    }

    @MainActor func testShareImageDrawsTheSummaryText() throws {
        // Not a flat background: some pixels differ from the top-left corner
        // (the purple background), so the summary's text was drawn.
        let image = try XCTUnwrap(WrappedShareRenderer.image(wrapped: fixture))
        let pixels = try XCTUnwrap(Self.rgbaPixels(of: image), "no readable bitmap: \(Self.describe(image))")
        XCTAssertGreaterThan(Self.countUnlikeCorner(pixels), 1000,
                             "blank share image: \(Self.describe(image)) \(Self.describe(pixels))")
    }

    // MARK: - Controls

    private typealias Controls = MobileWrappedStoryControls

    func testQuickTapOnTheRightHalfGoesNext() {
        XCTAssertEqual(Controls.release(translation: .zero, predictedEnd: .zero, heldFor: 0.1, x: 300, width: 400), .next)
    }

    func testQuickTapOnTheLeftHalfGoesBack() {
        XCTAssertEqual(Controls.release(translation: .zero, predictedEnd: .zero, heldFor: 0.1, x: 100, width: 400), .previous)
    }

    func testAHoldOnlyResumes() {
        XCTAssertEqual(Controls.release(translation: .zero, predictedEnd: .zero, heldFor: 0.3, x: 300, width: 400), .resume)
    }

    func testASidewaysDragOnlyResumes() {
        let drag = CGSize(width: 40, height: 0)
        XCTAssertEqual(Controls.release(translation: drag, predictedEnd: drag, heldFor: 0.1, x: 300, width: 400), .resume)
    }

    func testASwipeDownPastTheThresholdCloses() {
        let down = CGSize(width: 0, height: 121)
        XCTAssertEqual(Controls.release(translation: down, predictedEnd: down, heldFor: 0.5, x: 300, width: 400), .close)
        let short = CGSize(width: 0, height: 100)
        XCTAssertEqual(Controls.release(translation: short, predictedEnd: short, heldFor: 0.5, x: 300, width: 400), .resume)
    }

    func testAFlickDownCloses() {
        XCTAssertEqual(Controls.release(translation: CGSize(width: 0, height: 50),
                                        predictedEnd: CGSize(width: 0, height: 320),
                                        heldFor: 0.1, x: 300, width: 400), .close)
    }

    func testPausesWhileHeldPastTheThreshold() {
        XCTAssertFalse(Controls.isPaused(isActive: true, voiceOver: false, heldFor: nil, keyboardPaused: false))
        XCTAssertFalse(Controls.isPaused(isActive: true, voiceOver: false, heldFor: 0.2, keyboardPaused: false))
        XCTAssertTrue(Controls.isPaused(isActive: true, voiceOver: false, heldFor: 0.3, keyboardPaused: false))
    }

    func testPausesWhenNotActiveUnderVoiceOverOrFromTheKeyboard() {
        XCTAssertTrue(Controls.isPaused(isActive: false, voiceOver: false, heldFor: nil, keyboardPaused: false))
        XCTAssertTrue(Controls.isPaused(isActive: true, voiceOver: true, heldFor: nil, keyboardPaused: false))
        XCTAssertTrue(Controls.isPaused(isActive: true, voiceOver: false, heldFor: nil, keyboardPaused: true))
    }

    // MARK: - Helpers

    /// The image redrawn as 8-bit RGBA, top-left first; nil without a CGImage.
    private static func rgbaPixels(of image: UIImage) -> [UInt8]? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }

    /// Pixels whose colour is more than 40 (of 255) from the first pixel's in
    /// any channel. A tight loop with no allocation: Debug builds run it on CI.
    private static func countUnlikeCorner(_ pixels: [UInt8]) -> Int {
        pixels.withUnsafeBufferPointer { bytes in
            guard bytes.count >= 4 else { return 0 }
            let red = Int(bytes[0]), green = Int(bytes[1]), blue = Int(bytes[2])
            var differing = 0
            var offset = 0
            while offset + 3 < bytes.count {
                if abs(Int(bytes[offset]) - red) > 40 || abs(Int(bytes[offset + 1]) - green) > 40
                    || abs(Int(bytes[offset + 2]) - blue) > 40 {
                    differing += 1
                }
                offset += 4
            }
            return differing
        }
    }

    // A failure names what was drawn: no bitmap, all transparent, or one flat colour.
    private static func describe(_ image: UIImage) -> String {
        "size=\(image.size) scale=\(image.scale) cg=\(image.cgImage != nil) ci=\(image.ciImage != nil)"
    }

    private static func describe(_ pixels: [UInt8]) -> String {
        var transparent = 0
        var offset = 3
        while offset < pixels.count {
            if pixels[offset] == 0 { transparent += 1 }
            offset += 4
        }
        let corner = pixels.prefix(4).map(String.init).joined(separator: ",")
        return "corner=\(corner) transparent=\(transparent)/\(pixels.count / 4)"
    }
}
