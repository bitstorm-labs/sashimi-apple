import SwiftUI

/// How Home's scrolling rows reveal the fixed hero, with or without the
/// Wrapped banner. The banner sits in the hero's bottom band and the clear
/// spacer above it shrinks by as much, so the first row stays put: pushed
/// past the screen's foot, the focused first row made the focus engine scroll
/// every row up over the hero's text. The hero keeps its text above the banner.
struct HomeHeroReveal {
    /// How far the first row overlaps the hero's faded bottom edge.
    static let overlap: CGFloat = 48
    /// The rows' `LazyVStack` spacing.
    static let rowSpacing: CGFloat = 40
    /// Space between the hero's text and the banner's top.
    static let textGap: CGFloat = 24
    /// tvOS's top safe-area inset. The hero runs to the screen's top edge, so
    /// with the banner squeezing it the centred text would ride up into the
    /// overscan band; it starts no higher than this and drops lines instead.
    static let overscanInset: CGFloat = 60

    let heroHeight: CGFloat
    /// nil while no banner shows.
    let bannerHeight: CGFloat?

    /// The clear spacer at the top of the rows.
    var spacerHeight: CGFloat {
        max(0, heroHeight - Self.overlap - (bannerHeight.map { $0 + Self.rowSpacing } ?? 0))
    }

    /// Kept clear under the hero's text (`HeroLayout.textBottomClearance`).
    var heroTextClearance: CGFloat {
        bannerHeight.map { $0 + Self.textGap } ?? 0
    }

    var bannerTop: CGFloat { spacerHeight + Self.rowSpacing }

    var firstRowTop: CGFloat {
        spacerHeight + Self.rowSpacing + (bannerHeight.map { $0 + Self.rowSpacing } ?? 0)
    }

    /// The tvOS hero's layout: its text kept above the banner while that shows.
    var heroLayout: HeroLayout {
        var layout = HeroLayout.tv
        layout.textBottomClearance = heroTextClearance
        if bannerHeight != nil { layout.topInset = Self.overscanInset }
        return layout
    }
}
