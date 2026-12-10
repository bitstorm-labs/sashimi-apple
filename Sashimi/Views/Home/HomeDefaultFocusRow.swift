import CoreGraphics

/// Which Home row takes default focus: the first one on screen. The Wrapped
/// row pinned above the rows takes it instead while it shows (as on Roku):
/// with launch focus one row lower, the focus engine scrolled every row up
/// over the hero's text to fit the focused row (seen on a real Apple TV,
/// 2026-12-10). "Hide Wrapped" hands focus back to the first real row.
enum HomeDefaultFocusRow {
    static func id(in rows: [HomeRowConfig], isOnScreen: (HomeRowConfig) -> Bool) -> String? {
        rows.first { $0.isVisible && $0.type != .hero && isOnScreen($0) }?.id
    }

    /// The row id that prefers default focus, or nil while the Wrapped card has it.
    static func id(in rows: [HomeRowConfig], wrappedShows: Bool,
                   isOnScreen: (HomeRowConfig) -> Bool) -> String? {
        wrappedShows ? nil : id(in: rows, isOnScreen: isOnScreen)
    }
}

/// How dark the fixed hero goes as the rows scroll up over it. Any scroll at
/// all starts dimming it, so a row partway over the hero's text never sits on
/// undimmed text; a full row's worth of scroll is fully dark.
enum HomeHeroFade {
    static let fullAt: CGFloat = 160

    static func opacity(scrolledBy offset: CGFloat, topRowIsPastHero: Bool) -> Double {
        if topRowIsPastHero { return 1 }
        return Double(min(1, max(0, offset / fullAt)))
    }
}
