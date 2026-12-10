import SwiftUI
import XCTest
@testable import SashimiMobile

// TEMPORARY CI diagnostic for the blank share image on iOS 27.2 / iPhone Duo.
// Every test fails on purpose with a description; removed once the cause is known.
final class WrappedShareRendererDiagnosticsTests: XCTestCase {
    private static let json = """
    {"year":2026,"window":{"opens":"2026-12-01","closes":"2027-01-07","open":true},"preview":false,
    "eligible":true,"since":"2026-01-26","totalSeconds":2840400,"episodes":2237,"movies":20,
    "showOfYear":{"id":"s1","name":"Doctor Who","seconds":252000,"episodes":214},"topShows":[],
    "movieOfYear":null,"topGenre":"Drama","viewerType":"night_owl","peakHour":22,
    "biggestDay":null,"longestStreakDays":23}
    """

    @MainActor func testDiagnoseShareRenderer() throws {
        let wrapped = try JSONDecoder().decode(Wrapped.self, from: Data(Self.json.utf8))
        var lines: [String] = []
        let screen = UIScreen.main
        lines.append("os=\(UIDevice.current.systemVersion) model=\(UIDevice.current.model) screenScale=\(screen.scale) bounds=\(screen.bounds.size)")
        lines.append("share: " + Self.describe(WrappedShareRenderer.image(wrapped: wrapped)))

        let plain = ImageRenderer(content: Text("Hello").font(.system(size: 40)).foregroundStyle(.white)
            .frame(width: 200, height: 100).background(Color.black))
        plain.scale = 3
        lines.append("plainText.uiImage: " + Self.describe(plain.uiImage))
        lines.append("plainText.cgImage: " + Self.describe(plain.cgImage.map { UIImage(cgImage: $0) }))

        let shape = ImageRenderer(content: Rectangle().fill(Color.white).frame(width: 50, height: 50)
            .frame(width: 200, height: 100).background(Color.black))
        shape.scale = 3
        lines.append("shape.uiImage: " + Self.describe(shape.uiImage))

        let theme = WrappedThemeColors.purple
        let card = ImageRenderer(content: WrappedCardView(card: .summary, wrapped: wrapped, theme: theme,
                                                         posters: [:], layout: .phone)
            .environment(\.wrappedAnimatesEntrance, false)
            .frame(width: 390, height: 693).background(Color(theme.background)))
        card.scale = 1
        lines.append("card@1x: " + Self.describe(card.uiImage))

        XCTFail("DIAG\n" + lines.joined(separator: "\n"))
    }

    private static func describe(_ image: UIImage?) -> String {
        guard let image else { return "nil UIImage" }
        var out = "size=\(image.size) scale=\(image.scale) cg=\(image.cgImage != nil) ci=\(image.ciImage != nil)"
        guard let cg = image.cgImage else { return out }
        out += " px=\(cg.width)x\(cg.height) bpc=\(cg.bitsPerComponent) bpp=\(cg.bitsPerPixel) alpha=\(cg.alphaInfo.rawValue) info=\(cg.bitmapInfo.rawValue) space=\(cg.colorSpace?.name as String? ?? "nil")"
        let width = cg.width, height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return out + " (redraw context failed)" }
        var colours = Set<UInt32>()
        var transparent = 0
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            if pixels[offset + 3] == 0 { transparent += 1 }
            if colours.count < 64 {
                colours.insert(UInt32(pixels[offset]) << 24 | UInt32(pixels[offset + 1]) << 16
                               | UInt32(pixels[offset + 2]) << 8 | UInt32(pixels[offset + 3]))
            }
        }
        let corner = pixels[0..<4].map(String.init).joined(separator: ",")
        let mid = (height / 2 * width + width / 2) * 4
        let centre = pixels[mid..<mid + 4].map(String.init).joined(separator: ",")
        return out + " corner=\(corner) centre=\(centre) transparent=\(transparent)/\(width * height) distinct>=\(colours.count)"
    }
}
