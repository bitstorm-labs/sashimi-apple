import SwiftUI
import UIKit

extension Color {
    /// SwiftUI bridge for the plain HSB values the Wrapped rules work in.
    init(_ hsb: WrappedHSB) {
        self.init(hue: hsb.hue, saturation: hsb.saturation, brightness: hsb.brightness)
    }
}

/// A title's poster, or a palette tile with its name when the title is
/// unmatched (no item id) or its poster didn't load. Never loads anything:
/// the host passes in the posters it has, keyed by item id.
struct WrappedPosterView: View {
    let id: String?
    let name: String
    let posters: [String: UIImage]
    var cornerRadius: CGFloat = 12
    /// A small row tile shows the initial; the name sits beside it.
    var compact = false

    private static let tileThemes: [WrappedThemeColors] = [.purple, .teal, .coral, .navy, .charcoal, .pink, .amber]

    /// A stable palette colour for a title, so its tile looks the same every time.
    static func tileTheme(for name: String) -> WrappedThemeColors {
        let sum = name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return tileThemes[abs(sum) % tileThemes.count]
    }

    var body: some View {
        Color.clear
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay { content }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var content: some View {
        if let id, let image = posters[id] {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            tile
        }
    }

    private var tile: some View {
        let theme = Self.tileTheme(for: name)
        return ZStack {
            Color(theme.background)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color(theme.text).opacity(0.25), lineWidth: compact ? 1 : 2)
            Text(compact ? String(name.prefix(1)) : name)
                .font(.system(size: compact ? 22 : 40, weight: .heavy))
                .foregroundStyle(Color(theme.text))
                .multilineTextAlignment(.center)
                .lineLimit(compact ? 1 : 4)
                .minimumScaleFactor(0.4)
                .padding(compact ? 4 : 16)
        }
    }
}
