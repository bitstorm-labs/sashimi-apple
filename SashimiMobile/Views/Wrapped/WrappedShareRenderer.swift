import SwiftUI
import UIKit

/// The image Share sends: the summary card, drawn at a phone's size.
enum WrappedShareRenderer {
    static let size = CGSize(width: 390, height: 693)

    /// The summary at `size`, scale 3 (1170 × 2079). The entrance animation is
    /// off: `ImageRenderer` draws before it runs, so the text would be invisible.
    @MainActor
    static func image(wrapped: Wrapped, posters: [String: UIImage]) -> UIImage? {
        let theme = WrappedThemeColors.theme(for: .summary, wrapped: wrapped, poster: nil)
        let card = WrappedCardView(card: .summary, wrapped: wrapped, theme: theme, posters: posters, layout: .phone)
            .environment(\.wrappedAnimatesEntrance, false)
            .frame(width: size.width, height: size.height)
            .background(Color(theme.background))
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        return renderer.uiImage
    }
}
