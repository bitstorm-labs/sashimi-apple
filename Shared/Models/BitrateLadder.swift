import Foundation

/// The Maximum Bitrate list every Sashimi app shares (Roku, Android, tvOS,
/// iPhone, iPad, Mac), highest first, Auto first. The stored value is bits
/// per second under the `maxBitrate` default; 0 is Auto.
enum BitrateLadder {
    struct Option: Equatable {
        /// Bits per second; 0 = Auto.
        let bitrate: Int
        /// "4K", "1080p" ...; nil for Auto.
        let tier: String?
        /// The label's resolution as a pixel-width cap: nil for Auto and for
        /// every 4K option (20 Mbps and above never scale the picture down).
        let maxWidth: Int?
        /// "80 Mbps", "720 kbps"; nil for Auto.
        let rate: String?

        /// tvOS style: "4K - 80 Mbps".
        var tvTitle: String {
            guard let tier, let rate else { return String(localized: "Auto") }
            return "\(tier) - \(rate)"
        }

        /// iPhone / iPad / Mac style: "4K (80 Mbps)".
        var mobileTitle: String {
            guard let tier, let rate else { return String(localized: "Auto") }
            return "\(tier) (\(rate))"
        }
    }

    static let options: [Option] = [
        Option(bitrate: 0, tier: nil, maxWidth: nil, rate: nil),
        Option(bitrate: 120_000_000, tier: "4K", maxWidth: nil, rate: "120 Mbps"),
        Option(bitrate: 80_000_000, tier: "4K", maxWidth: nil, rate: "80 Mbps"),
        Option(bitrate: 40_000_000, tier: "4K", maxWidth: nil, rate: "40 Mbps"),
        Option(bitrate: 20_000_000, tier: "4K", maxWidth: nil, rate: "20 Mbps"),
        Option(bitrate: 8_000_000, tier: "1080p", maxWidth: 1920, rate: "8 Mbps"),
        Option(bitrate: 4_000_000, tier: "720p", maxWidth: 1280, rate: "4 Mbps"),
        Option(bitrate: 2_000_000, tier: "720p", maxWidth: 1280, rate: "2 Mbps"),
        Option(bitrate: 1_000_000, tier: "480p", maxWidth: 854, rate: "1 Mbps"),
        Option(bitrate: 720_000, tier: "360p", maxWidth: 640, rate: "720 kbps"),
    ]

    /// The width cap that goes with a Maximum Bitrate setting: the label's
    /// resolution, from the option the value maps to. Nil for Auto and 4K.
    static func maxWidth(forBitrate bitrate: Int) -> Int? {
        let target = mapped(bitrate)
        return options.first { $0.bitrate == target }?.maxWidth
    }

    static let floorBitrate = 720_000

    /// A saved cap mapped onto the list: the nearest option that is not
    /// higher, so a cap is never raised. 3 Mbps (the retired "480p" option,
    /// already played as the 4 Mbps tier) is the one exception and becomes 4.
    /// 0 and anything negative is Auto; below 720 kbps is 720 kbps.
    static func mapped(_ bitrate: Int) -> Int {
        if bitrate <= 0 { return 0 }
        if bitrate == 3_000_000 { return 4_000_000 }
        return options.first { $0.bitrate > 0 && $0.bitrate <= bitrate }?.bitrate ?? floorBitrate
    }

    /// Maps the stored `maxBitrate` and writes it back when it was off the
    /// list, so the picker shows a real option. Once: a mapped value maps to
    /// itself. Returns whether it wrote.
    @discardableResult
    static func migrateStored(in defaults: UserDefaults = .standard, key: String = "maxBitrate") -> Bool {
        guard defaults.object(forKey: key) != nil else { return false }
        let stored = defaults.integer(forKey: key)
        let target = mapped(stored)
        guard target != stored else { return false }
        defaults.set(target, forKey: key)
        return true
    }
}
