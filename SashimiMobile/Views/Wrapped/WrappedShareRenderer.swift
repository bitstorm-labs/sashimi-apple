import SwiftUI
import UIKit

/// The image Share sends: the summary card, drawn at a phone's size.
enum WrappedShareRenderer {
    static let size = CGSize(width: 390, height: 693)
    static let scale: CGFloat = 3

    /// The summary at `size`, scale 3 (1170 × 2079), or nil if it can't be
    /// drawn, in which case Share isn't offered. A blank image is never handed out.
    ///
    /// The summary draws no poster, so this never waits on the server. The
    /// entrance animation is off: `ImageRenderer` draws before it runs, so the
    /// text would be invisible.
    @MainActor
    static func image(wrapped: Wrapped) -> UIImage? {
        firstDrawn { render(wrapped) }
    }

    /// The first of up to two renders that isn't blank, else nil.
    @MainActor
    static func firstDrawn(_ render: () -> UIImage?) -> UIImage? {
        for _ in 0..<2 {
            if let image = render(), !isBlank(image) { return image }
        }
        return nil
    }

    /// Whether every pixel is the same colour, which includes fully transparent
    /// and no bitmap at all. One pass over the pixels: a few milliseconds.
    static func isBlank(_ image: UIImage) -> Bool {
        guard let cgImage = image.cgImage else { return true }
        let width = cgImage.width, height = cgImage.height
        guard width > 0, height > 0 else { return true }
        var pixels = [UInt32](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return true }
        return pixels.withUnsafeBufferPointer { words in
            guard let first = words.first else { return true }
            return !words.contains { $0 != first }
        }
    }

    /// Draws the card's display list with CoreGraphics into a bitmap we own.
    /// `ImageRenderer.uiImage` once returned a never-written (fully transparent)
    /// bitmap on the iOS 27.2 simulator, even though the card has an opaque
    /// background; drawing through `render(rasterizationScale:renderer:)` takes
    /// that rasterizer out of the path.
    /// One render with no blank check (`image(wrapped:)` adds that); internal
    /// so tests can check this path on its own.
    @MainActor
    static func render(_ wrapped: Wrapped) -> UIImage? {
        let theme = WrappedThemeColors.theme(for: .summary, wrapped: wrapped, poster: nil)
        let card = WrappedCardView(card: .summary, wrapped: wrapped, theme: theme, posters: [:], layout: .phone)
            .environment(\.wrappedAnimatesEntrance, false)
            .frame(width: size.width, height: size.height)
            .background(Color(theme.background))
            .environment(\.colorScheme, .dark)
            // The picture is the same whatever the sender's text size.
            .environment(\.dynamicTypeSize, .large)
        let renderer = ImageRenderer(content: card)
        renderer.proposedSize = ProposedViewSize(size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.preferredRange = .standard
        // The card's background is opaque; a render that draws nothing comes
        // out black, which `isBlank` still catches.
        format.opaque = true
        var rendered = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            renderer.render(rasterizationScale: scale) { _, draw in
                // `draw` expects CoreGraphics' bottom-left origin; UIKit's
                // context is top-left, so flip it or the card comes out upside down.
                let cgContext = context.cgContext
                cgContext.translateBy(x: 0, y: size.height)
                cgContext.scaleBy(x: 1, y: -1)
                draw(cgContext)
                rendered = true
            }
        }
        return rendered ? image : nil
    }
}
