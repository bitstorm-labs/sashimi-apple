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
        XCTAssertGreaterThan(Self.pixelsUnlikeCorner(in: image), 1000,
                             WrappedShareRendererDiagnosticsTests.summary(image))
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

    private static func pixelsUnlikeCorner(in image: UIImage) -> Int {
        guard let cgImage = image.cgImage else { return 0 }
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
        guard drawn else { return 0 }
        let corner = Array(pixels[0..<3])
        var differing = 0
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let delta = (0..<3).map { abs(Int(pixels[offset + $0]) - Int(corner[$0])) }.max() ?? 0
            if delta > 40 { differing += 1 }
        }
        return differing
    }
}
