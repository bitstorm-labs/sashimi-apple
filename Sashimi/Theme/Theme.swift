import SwiftUI

// MARK: - Colors

enum SashimiTheme {
    static let background = Color(red: 0.07, green: 0.07, blue: 0.09)
    static let cardBackground = Color(white: 0.12)
    /// The active server's accent: purple on Jellyfin, gold on Plex. Read on
    /// each redraw; the root view is keyed on the active session, so a server
    /// switch rebuilds everything tinted with it.
    @MainActor static var accent: Color { ServerAccent.active }
    /// The accent for text on the dark background (passes WCAG AA; #943).
    @MainActor static var accentText: Color { ServerAccent.activeText }
    /// Text and icons on a solid accent fill: white on purple, dark on gold.
    @MainActor static var accentForeground: Color { ServerAccent.activeForeground }
    static let accentSecondary = Color(red: 0.95, green: 0.65, blue: 0.25)
    // Interactive links / action glyphs (See All, Show More, the Continue
    // Watching play symbol) — the original sky-blue accent, kept distinct from
    // the purple brand accent so tappable affordances read as links.
    static let link = Color(red: 0.36, green: 0.68, blue: 0.90)
    // Focus rings, borders and focus tints: the brand accent, matching the
    // Roku app's purple focus rings. Draw it as a stroke or a low-opacity
    // fill; where a focused control is a solid white platter (primary Play,
    // guide day chips) the ring around it carries the accent instead. Keep
    // "current"/"selected" markers in a different colour (the current-episode
    // ring is white) so they never read as focus.
    @MainActor static var focus: Color { accent }
    static let textPrimary = Color.white
    static let textSecondary = Color(white: 0.75)
    static let textTertiary = Color(white: 0.55)
    @MainActor static var focusGlow: Color { accent.opacity(0.45) }
    static let progressBackground = Color(white: 0.25)
    static let success = Color.green
    static let warning = Color.orange
    static let error = Color.red
    static let overlay = Color.black.opacity(0.7)
    // Watchlist: the "Use Plex too?" card and the "Synced with Plex" line.
    static let plexCardBackground = Color(red: 0.11, green: 0.16, blue: 0.23)
    static let syncedText = Color(red: 0.62, green: 0.86, blue: 0.70)
    static let syncedBackground = Color(red: 0.09, green: 0.15, blue: 0.11)
}

// MARK: - Corner Radius

enum CornerRadius {
    static let small: CGFloat = 8
    static let medium: CGFloat = 12
    static let large: CGFloat = 16
    static let xl: CGFloat = 24
}

// MARK: - Animation

enum Animation {
    static let fast: Double = 0.15
    static let normal: Double = 0.3
    static let slow: Double = 0.5
    static let focusSpring = SwiftUI.Animation.spring(response: 0.3, dampingFraction: 0.7)
}

// MARK: - Spacing

enum Spacing {
    /// 80pt - Extra large spacing (screen edges, major sections)
    static let xl: CGFloat = 80
    /// 60pt - Large spacing (between sections)
    static let lg: CGFloat = 60
    /// 40pt - Medium spacing (between related elements)
    static let md: CGFloat = 40
    /// 20pt - Small spacing (within components)
    static let sm: CGFloat = 20
    /// 10pt - Extra small spacing (tight layouts)
    static let xs: CGFloat = 10
    /// 4pt - Minimal spacing
    static let xxs: CGFloat = 4
}

// MARK: - Typography

enum Typography {
    // Display sizes - for hero sections
    static let displayLarge: Font = .system(size: 76, weight: .bold)
    static let displayMedium: Font = .system(size: 56, weight: .bold)

    // Headlines - for section titles
    static let headline: Font = .system(size: 40, weight: .bold)
    static let headlineSmall: Font = .system(size: 32, weight: .semibold)

    // Titles - for card titles, list items
    static let title: Font = .system(size: 28, weight: .semibold)
    static let titleSmall: Font = .system(size: 24, weight: .medium)

    // Body - for descriptions, metadata
    static let body: Font = .system(size: 24)
    static let bodySmall: Font = .system(size: 20)

    // Caption - for secondary info
    static let caption: Font = .system(size: 18)
    static let captionSmall: Font = .system(size: 16)
}

// MARK: - Sizing (10-foot UI minimums)

enum Sizing {
    /// Minimum focusable element width
    static let minFocusableWidth: CGFloat = 120
    /// Minimum focusable element height
    static let minFocusableHeight: CGFloat = 80

    // Card sizes
    static let posterWidth: CGFloat = 220
    static let posterHeight: CGFloat = 330
    static let landscapeCardWidth: CGFloat = 320
    static let landscapeCardHeight: CGFloat = 180

    // Icon sizes
    static let iconSmall: CGFloat = 24
    static let iconMedium: CGFloat = 32
    static let iconLarge: CGFloat = 48
}
