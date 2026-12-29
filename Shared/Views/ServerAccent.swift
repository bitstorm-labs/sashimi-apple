import SwiftUI

/// The accent colour of the kind of server in use: Sashimi's purple on
/// Jellyfin, Plex's gold on Plex. Text and icons drawn on the accent use
/// `foreground(for:)`, white on purple and near-black on gold.
enum ServerAccent {
    /// Today's purple (both themes define the same value).
    static let jellyfin = Color(red: 140 / 255, green: 92 / 255, blue: 199 / 255)
    /// Plex gold, #E5A00D.
    static let plex = Color(red: 229 / 255, green: 160 / 255, blue: 13 / 255)
    /// The foreground on Plex gold: near-black with a warm cast (#1A1200).
    static let plexForeground = Color(red: 26 / 255, green: 18 / 255, blue: 0)

    static func color(for kind: ServerKind) -> Color {
        switch kind {
        case .jellyfin: return jellyfin
        case .plex: return plex
        }
    }

    /// Text and icons drawn on a solid `color(for:)` fill.
    static func foreground(for kind: ServerKind) -> Color {
        switch kind {
        case .jellyfin: return .white
        case .plex: return plexForeground
        }
    }

    /// The brighter logo purple (#BD3EED) of the 4K badge and the selected
    /// side-menu item on Jellyfin; Plex gold on Plex.
    static func logoColor(for kind: ServerKind) -> Color {
        switch kind {
        case .jellyfin: return Color(red: 189 / 255, green: 62 / 255, blue: 237 / 255)
        case .plex: return plex
        }
    }

    /// Behind the accent in a watched-progress bar. The purple reads 2.2:1 on
    /// the usual grey; on this it is 3:1, WCAG's least for a bar (#943). The
    /// gold has more than that on the grey.
    static func progressTrack(for kind: ServerKind) -> Color {
        Color(white: kind == .jellyfin ? 0.16 : 0.25)
    }

    /// The accent darkened: the unfilled part of a filling Play button. Plex's
    /// is dimmed less, so the dark foreground still reads on it.
    static func deep(for kind: ServerKind) -> Color {
        switch kind {
        case .jellyfin: return Color(red: 74 / 255, green: 50 / 255, blue: 108 / 255)
        case .plex: return Color(red: 168 / 255, green: 124 / 255, blue: 34 / 255)
        }
    }

    /// The accent lifted toward white, for small text on a dark background
    /// tinted with the accent.
    static func lifted(for kind: ServerKind) -> Color {
        switch kind {
        case .jellyfin: return Color(red: 178 / 255, green: 142 / 255, blue: 222 / 255)
        case .plex: return Color(red: 238 / 255, green: 194 / 255, blue: 100 / 255)
        }
    }

    #if DEBUG
    /// Tests point the accent at their own SessionManager.
    @MainActor static var testSession: SessionManager?

    /// Debug builds: `SASHIMI_ACCENT_DEMO=plex|jellyfin` forces the accent,
    /// for simulator screenshots without signing in to a server.
    static let demoKind: ServerKind? =
        ProcessInfo.processInfo.environment["SASHIMI_ACCENT_DEMO"].flatMap(ServerKind.init(rawValue:))
    #endif

    /// The active server's kind; Jellyfin when signed out.
    @MainActor static var activeKind: ServerKind {
        #if DEBUG
        if let demoKind { return demoKind }
        return (testSession ?? SessionManager.shared).activeServer?.kind ?? .jellyfin
        #else
        return SessionManager.shared.activeServer?.kind ?? .jellyfin
        #endif
    }

    @MainActor static var active: Color { color(for: activeKind) }
    /// The active accent for text: the full purple reads 3.98:1 on the app
    /// background, under WCAG AA's 4.5:1; lifted is 6.95:1 (#943).
    @MainActor static var activeText: Color { lifted(for: activeKind) }
    @MainActor static var activeProgressTrack: Color { progressTrack(for: activeKind) }
    @MainActor static var activeForeground: Color { foreground(for: activeKind) }
}
