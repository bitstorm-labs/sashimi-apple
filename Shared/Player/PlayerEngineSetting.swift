import Foundation

/// The Player setting: which engine plays video. Stored under `playerEngine`
/// (`PlaybackSettings.playerEngine`); `PlaybackEngineSelection` turns it into
/// an engine per title.
enum PlayerEngineSetting: String, CaseIterable, Identifiable {
    case automatic
    case mpv
    case apple

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return String(localized: "Automatic")
        case .mpv: return "mpv"
        case .apple: return String(localized: "Apple")
        }
    }

    var summary: String {
        switch self {
        case .automatic:
            return String(localized: "Automatic plays most videos with mpv and uses Apple's player for Dolby Vision on TVs that support it.")
        case .mpv:
            return String(localized: "Plays every video with mpv, including formats Apple's player can't open without the server converting them.")
        case .apple:
            return String(localized: "Plays every video with Apple's player. The server converts formats it can't open.")
        }
    }
}
