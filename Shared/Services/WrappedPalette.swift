import Foundation

/// A colour as plain HSB, so the rules stay free of SwiftUI.
struct WrappedHSB: Equatable {
    let hue: Double
    let saturation: Double
    let brightness: Double

    init(hue: Double, saturation: Double, brightness: Double) {
        self.hue = hue
        self.saturation = saturation
        self.brightness = brightness
    }

    init(hex: UInt32) {
        let red = Double((hex >> 16) & 0xFF) / 255
        let green = Double((hex >> 8) & 0xFF) / 255
        let blue = Double(hex & 0xFF) / 255
        self = Self.fromRGB(red: red, green: green, blue: blue)
    }

    static func fromRGB(red: Double, green: Double, blue: Double) -> WrappedHSB {
        let high = max(red, green, blue)
        let low = min(red, green, blue)
        let delta = high - low
        var hue = 0.0
        if delta > 0 {
            if high == red {
                hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6)
            } else if high == green {
                hue = (blue - red) / delta + 2
            } else {
                hue = (red - green) / delta + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        return WrappedHSB(hue: hue, saturation: high == 0 ? 0 : delta / high, brightness: high)
    }
}

struct WrappedThemeColors: Equatable {
    let background: WrappedHSB
    let text: WrappedHSB
    let secondary: WrappedHSB

    private init(_ background: UInt32, _ text: UInt32, _ secondary: UInt32) {
        self.init(background: WrappedHSB(hex: background), text: WrappedHSB(hex: text),
                  secondary: WrappedHSB(hex: secondary))
    }

    init(background: WrappedHSB, text: WrappedHSB, secondary: WrappedHSB) {
        self.background = background
        self.text = text
        self.secondary = secondary
    }

    static let purple = WrappedThemeColors(0x26215C, 0xEEEDFE, 0xAFA9EC)
    static let teal = WrappedThemeColors(0x04342C, 0xE1F5EE, 0x9FE1CB)
    static let coral = WrappedThemeColors(0x4A1B0C, 0xFAECE7, 0xF5C4B3)
    static let navy = WrappedThemeColors(0x042C53, 0xE6F1FB, 0xB5D4F4)
    static let charcoal = WrappedThemeColors(0x2C2C2A, 0xF1EFE8, 0xB4B2A9)
    static let pink = WrappedThemeColors(0x4B1528, 0xFBEAF0, 0xF4C0D1)
    static let amber = WrappedThemeColors(0x412402, 0xFAEEDA, 0xFAC775)

    /// The fixed colour for a card; the poster card takes the poster's colours when it has them.
    static func theme(for card: WrappedCard, wrapped: Wrapped, poster: WrappedThemeColors?) -> WrappedThemeColors {
        if card == WrappedPolicy.posterCard(for: wrapped), let poster { return poster }
        switch card {
        case .intro, .summary: return .purple
        case .time: return .teal
        case .count: return .coral
        case .showOfYear: return .navy
        case .topShows: return .charcoal
        case .movieOfYear: return .pink
        case .habits: return .amber
        }
    }
}

/// Colours drawn from a poster's average colour, kept dark enough for light text.
enum WrappedPosterPalette {
    static let maxBackgroundBrightness = 0.32

    // The RGB triple is the agreed interface (Sappho's `forCover` shape).
    // swiftlint:disable:next large_tuple
    static func forPoster(average: (red: Double, green: Double, blue: Double)) -> WrappedThemeColors {
        let base = WrappedHSB.fromRGB(red: average.red, green: average.green, blue: average.blue)
        // Ported unchanged from Sappho's `WrapPalette.forCover`.
        let background = WrappedHSB(
            hue: base.hue,
            saturation: min(base.saturation, 0.75),
            brightness: min(max(base.brightness * 0.45, 0.14), maxBackgroundBrightness))
        let text = WrappedHSB(hue: base.hue, saturation: min(base.saturation, 0.10), brightness: 0.97)
        let secondary = WrappedHSB(hue: base.hue, saturation: min(base.saturation, 0.30), brightness: 0.88)
        return WrappedThemeColors(background: background, text: text, secondary: secondary)
    }
}
