import Foundation

/// The player's per-session quality tiers (the Quality menu on both tvOS and
/// iOS): the shared Maximum Bitrate list (`BitrateLadder`), same steps, same
/// resolution caps. Raw values are used in diagnostics and must stay stable.
enum QualityOption: String, CaseIterable, Identifiable {
    case auto = "auto"
    // 20 Mbps and above say 4K and never cap the picture (4K streams run at
    // 15-40 Mbps, so a 1080p cap converted files that would have fit).
    case quality4K120 = "4k-120m"
    case quality4K80 = "4k-80m"
    case quality4K40 = "4k-40m"
    case quality4K20 = "4k-20m"
    case quality1080p = "1080"
    case quality720p = "720"
    // Low-bandwidth tiers (Plex offers the same rungs).
    case quality720pLow = "720-2m"
    case quality480p = "480-1m"
    case quality360p = "360"
    /// mpv only: the file as it is, no cap and direct play forced. Declared
    /// last so the Apple menus' tiers (and `allCases`' order) stay as they
    /// were; `standardTiers`/`lowBandwidthTiers` leave it out.
    case original = "original"

    var id: String { rawValue }

    /// The resolution alone ("720p"). Two tiers share 720p and 480p, so the
    /// menu uses `menuTitle`, which adds the bitrate.
    var displayName: String {
        switch self {
        case .auto: return String(localized: "Auto")
        case .original: return String(localized: "Original")
        case .quality4K120, .quality4K80, .quality4K40, .quality4K20: return "4K"
        case .quality1080p: return "1080p"
        case .quality720p, .quality720pLow: return "720p"
        case .quality480p: return "480p"
        case .quality360p: return "360p"
        }
    }

    /// Menu row text, the Roku OSD form: "720p · 2 Mbps". Auto and Original
    /// (no bitrate) keep their names.
    var menuTitle: String {
        guard let maxBitrate else { return displayName }
        return "\(displayName) · \(PlaybackSelection.bitrateLabel(maxBitrate))"
    }

    var maxBitrate: Int? {
        switch self {
        case .auto, .original: return nil  // No limit
        case .quality4K120: return 120_000_000
        case .quality4K80: return 80_000_000
        case .quality4K40: return 40_000_000
        case .quality4K20: return 20_000_000
        case .quality1080p: return 8_000_000
        case .quality720p: return 4_000_000
        case .quality720pLow: return 2_000_000
        case .quality480p: return 1_000_000
        case .quality360p: return 720_000
        }
    }

    /// Pixel width cap for the tier (nil: none, which is every 4K tier).
    ///
    /// The bitrate cap alone does not change resolution: a 1080p source already
    /// under the cap is simply passed through, so picking "720p" on a 7 Mbps
    /// 1080p file produced a 1080p stream and the OSD correctly kept saying
    /// 1080p. The width is what actually makes the tier mean what it says.
    var maxWidth: Int? {
        switch self {
        case .auto, .original, .quality4K120, .quality4K80, .quality4K40, .quality4K20: return nil
        case .quality1080p: return 1920
        case .quality720p, .quality720pLow: return 1280
        case .quality480p: return 854
        case .quality360p: return 640
        }
    }

    /// Whether the tier belongs in the menu's "Low bandwidth" section.
    var isLowBandwidth: Bool {
        switch self {
        case .quality720pLow, .quality480p, .quality360p: return true
        default: return false
        }
    }

    /// Auto plus the full-quality tiers, in menu order.
    static var standardTiers: [QualityOption] { allCases.filter { !$0.isLowBandwidth && $0 != .original } }

    /// The mpv Quality menu's first section: Original, then the standard tiers.
    static var mpvTiers: [QualityOption] { [.original] + standardTiers }

    /// The "Low bandwidth" section, in menu order.
    static var lowBandwidthTiers: [QualityOption] { allCases.filter(\.isLowBandwidth) }

    /// The lowest tier there is: step-down never goes below it.
    static let floorBitrate = 720_000

    /// The tier to fall back to when playback at `bitrate` keeps stalling:
    /// roughly half the bitrate (never below the 720 kbps floor), with the
    /// width that tier carries. Nil once already at the floor.
    ///
    /// 120 → 4K·40, 40 → 4K·20, 20 → 1080p·8, 8 → 720p·4, 4 → 720p·2,
    /// 2 → 480p·1, 1 → 360p·720k. An Auto stream at 9.5 Mbps (the live
    /// remote-iPad case) halves to 720p·4.
    static func steppedDown(fromBitrate bitrate: Int) -> QualityOption? {
        guard bitrate > floorBitrate else { return nil }
        let target = max(bitrate / 2, floorBitrate)
        return allCases
            .filter { $0.maxBitrate.map { $0 <= target } ?? false }
            .max { ($0.maxBitrate ?? 0) < ($1.maxBitrate ?? 0) }
    }
}
