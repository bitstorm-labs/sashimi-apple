import SwiftUI
import XCTest
@testable import SashimiMobile

// TEMPORARY CI diagnostic for an intermittent blank share image on the iOS 27.2 runner.
// Renders the share image many times and fails with a summary of every render; removed
// once the cause is known.
final class WrappedShareRendererDiagnosticsTests: XCTestCase {
    private static let json = """
    {"year":2026,"window":{"opens":"2026-12-01","closes":"2027-01-07","open":true},"preview":false,
    "eligible":true,"since":"2026-01-26","totalSeconds":2840400,"episodes":2237,"movies":20,
    "showOfYear":{"id":"s1","name":"Doctor Who","seconds":252000,"episodes":214},"topShows":[],
    "movieOfYear":null,"topGenre":"Drama","viewerType":"night_owl","peakHour":22,
    "biggestDay":null,"longestStreakDays":23}
    """

    @MainActor func testDiagnoseShareRendererManyTimes() throws {
        let wrapped = try JSONDecoder().decode(Wrapped.self, from: Data(Self.json.utf8))
        var lines = ["os=\(UIDevice.current.systemVersion) state=\(UIApplication.shared.applicationState.rawValue)"]
        var bad = 0
        for attempt in 1...40 {
            let start = Date()
            let image = WrappedShareRenderer.image(wrapped: wrapped)
            let took = Date().timeIntervalSince(start)
            let summary = Self.summary(image)
            if !summary.hasPrefix("ok") {
                bad += 1
                lines.append("#\(attempt) \(String(format: "%.3f", took))s state=\(UIApplication.shared.applicationState.rawValue) \(summary)")
            }
        }
        lines.append("bad=\(bad)/40")
        XCTFail("DIAG " + lines.joined(separator: " || "))
    }

    /// "ok …" when the bitmap has pixels unlike its corner, otherwise what it was.
    static func summary(_ image: UIImage?) -> String {
        guard let image else { return "nil UIImage" }
        guard let cg = image.cgImage else { return "no cgImage ci=\(image.ciImage != nil) size=\(image.size)" }
        guard cg.bitsPerPixel == 32, let data = cg.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else {
            return "unreadable bpp=\(cg.bitsPerPixel) alpha=\(cg.alphaInfo.rawValue)"
        }
        let length = CFDataGetLength(data)
        let corner = (bytes[0], bytes[1], bytes[2], bytes[3])
        var differing = 0
        var transparent = 0
        var offset = 0
        while offset + 3 < length {
            if bytes[offset + 3] == 0 { transparent += 1 }
            let delta = max(abs(Int(bytes[offset]) - Int(corner.0)),
                            abs(Int(bytes[offset + 1]) - Int(corner.1)),
                            abs(Int(bytes[offset + 2]) - Int(corner.2)))
            if delta > 40 { differing += 1 }
            offset += 4
        }
        let head = differing > 1000 ? "ok" : "FLAT"
        return "\(head) differing=\(differing) transparent=\(transparent) corner=\(corner) px=\(cg.width)x\(cg.height) alpha=\(cg.alphaInfo.rawValue) info=\(cg.bitmapInfo.rawValue)"
    }
}
