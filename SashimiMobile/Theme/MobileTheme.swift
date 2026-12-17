import SwiftUI

// MARK: - Colors (Shared with tvOS)

enum MobileColors {
    static let background = Color(red: 0.07, green: 0.07, blue: 0.09)
    static let cardBackground = Color(white: 0.12)
    // Muted brand purple (#8C5CC7) for ambient UI accent — focus, progress,
    // scrubber. On-brand with the logo/badges but calmer than the full-
    // saturation #BD3EED, which stays reserved for the quality badges.
    // Plex's gold while a Plex server is active.
    @MainActor static var accent: Color { ServerAccent.active }
    /// Text and icons drawn on a solid accent fill: white on purple, dark on gold.
    @MainActor static var onAccent: Color { ServerAccent.activeForeground }
    // The accent for text: #8C5CC7 is 3.98:1 on the background, under WCAG
    // AA's 4.5:1; the lifted purple is 6.95:1 (#943).
    @MainActor static var accentText: Color { ServerAccent.activeText }
    // Interactive links / action glyphs (See All, Show More, the Continue
    // Watching play symbol) — the original sky-blue accent, distinct from the
    // purple brand accent so tappable affordances read as links.
    static let link = Color(red: 0.36, green: 0.68, blue: 0.90)
    static let accentSecondary = Color(red: 0.95, green: 0.65, blue: 0.25)
    static let textPrimary = Color.white
    static let textSecondary = Color(white: 0.75)
    static let textTertiary = Color(white: 0.55)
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

enum MobileCornerRadius {
    static let small: CGFloat = 6
    static let medium: CGFloat = 8
    static let large: CGFloat = 12
    static let xl: CGFloat = 16
}

// MARK: - Animation

enum MobileAnimation {
    static let fast: Double = 0.15
    static let normal: Double = 0.25
    static let slow: Double = 0.4
    static let spring = SwiftUI.Animation.spring(response: 0.3, dampingFraction: 0.7)
}

// MARK: - Spacing (iPad-appropriate)

enum MobileSpacing {
    /// 32pt - Between the major sections of a long page (iPad detail)
    static let xxl: CGFloat = 32
    /// 24pt - Extra large spacing (screen edges, major sections)
    static let xl: CGFloat = 24
    /// 20pt - Large spacing (between sections)
    static let lg: CGFloat = 20
    /// 16pt - Medium spacing (between related elements)
    static let md: CGFloat = 16
    /// 12pt - Small spacing (within components)
    static let sm: CGFloat = 12
    /// 8pt - Extra small spacing (tight layouts)
    static let xs: CGFloat = 8
    /// 4pt - Minimal spacing
    static let xxs: CGFloat = 4
}

// MARK: - Typography (iPad-scaled from tvOS)

enum MobileTypography {
    // Every style follows the person's text size on iPhone and iPad (#943):
    // each is the system text style whose default size is the old fixed size,
    // so nothing moves at the default setting. The Mac app uses the native Mac
    // idiom, where text styles are Mac-sized, so it keeps the fixed sizes.

    // Display sizes - for hero sections (tvOS: 76/56 → iPad: 34/28)
    static let displayLarge = scaled(34, weight: .bold)
    static let displayMedium = scaled(28, weight: .bold)

    // Headlines - for section titles (tvOS: 40/32 → iPad: 22/20)
    static let headline = scaled(22, weight: .bold)
    static let headlineSmall = scaled(20, weight: .semibold)

    // Titles - for card titles, list items (tvOS: 28/24 → iPad: 17/15)
    static let title = scaled(17, weight: .semibold)
    static let titleSmall = scaled(15, weight: .medium)

    // Body - for descriptions, metadata (tvOS: 24/20 → iPad: 15/14)
    static let body = scaled(15)
    /// 14pt has no text style of its own; it follows subheadline (15pt).
    static let bodySmall = scaled(14)

    // Caption - for secondary info (tvOS: 18/16 → iPad: 13/12)
    static let caption = scaled(13)
    static let captionSmall = scaled(12)

    /// The text style whose default size is `size`, or nil for a size no
    /// style has (that size stays fixed).
    static func textStyle(forSize size: CGFloat) -> Font.TextStyle? {
        switch size {
        case 11: return .caption2
        case 12: return .caption
        case 13: return .footnote
        case 14, 15: return .subheadline     // 14 has no style of its own: one point up
        case 16: return .callout
        case 17: return .body
        case 20: return .title3
        case 22: return .title2
        case 28: return .title
        case 34: return .largeTitle
        default: return nil
        }
    }

    /// `.system(size:weight:)` that follows Dynamic Type on iPhone and iPad
    /// when `size` is a text style's default size; fixed otherwise, and on Mac.
    static func scaled(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        #if targetEnvironment(macCatalyst)
        return .system(size: size, weight: weight, design: design)
        #else
        guard let style = textStyle(forSize: size) else {
            return .system(size: size, weight: weight, design: design)
        }
        return .system(style, design: design, weight: weight)
        #endif
    }
}

// MARK: - Sizing (iPad-appropriate)

enum MobileSizing {
    /// Minimum tappable area (Apple HIG: 44pt)
    static let minTappableSize: CGFloat = 44

    // Card sizes (tvOS: 220x330 → iPad: 140x210)
    static let posterWidth: CGFloat = 140
    static let posterHeight: CGFloat = 210

    // Landscape cards (tvOS: 320x180 → iPad: 220x124)
    static let landscapeCardWidth: CGFloat = 220
    static let landscapeCardHeight: CGFloat = 124

    // Continue watching cards (slightly larger for prominence)
    static let continueWatchingWidth: CGFloat = 160
    static let continueWatchingHeight: CGFloat = 90
    /// Home's Continue Watching cards on iPad and Mac (the row's default).
    static let homeContinueWatchingWidth: CGFloat = 280

    // Icon sizes
    static let iconSmall: CGFloat = 16
    static let iconMedium: CGFloat = 20
    static let iconLarge: CGFloat = 28

    // FinTV channel cards. Wider than any other card because the caption
    // carries a metadata line and two lines of synopsis, not just a title.
    static let channelCardWidth: CGFloat = 380
}

// MARK: - Phone Sizing

enum PhoneSizing {
    static let posterWidth: CGFloat = 110
    static let posterHeight: CGFloat = 165
    static let continueWatchingWidth: CGFloat = 200
    static let episodeCardHeight: CGFloat = 80
    static let channelCardWidth: CGFloat = 300
}

// MARK: - Poster Aspect Ratios

enum PosterAspectRatio {
    static let portrait: CGFloat = 2 / 3  // 0.667 - movie posters
    static let landscape: CGFloat = 16 / 9  // 1.778 - backdrops
    static let square: CGFloat = 1
}

// MARK: - Accent on a Plex server

extension View {
    /// The app's controls in Plex's gold while a Plex server is active. On
    /// Jellyfin nothing is set, so every control keeps the tint it has.
    @ViewBuilder
    func serverTint() -> some View {
        if ServerAccent.activeKind == .plex { tint(MobileColors.accent) } else { self }
    }

    /// For the label of a prominent (filled) button: near-black on gold,
    /// where the system's white would not read. Nothing changes on Jellyfin.
    @ViewBuilder
    func onServerTint() -> some View {
        if ServerAccent.activeKind == .plex { foregroundStyle(MobileColors.onAccent) } else { self }
    }
}
