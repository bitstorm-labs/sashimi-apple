import SwiftUI

/// The wording a title page's details use, the same on iPhone, iPad and Mac.
enum DetailText {
    /// How much of an overview shows. Opened at the accessibility text sizes,
    /// all of it: 50 lines cut a long one short.
    static func overviewLines(isExpanded: Bool, usual: Int, textSize: DynamicTypeSize) -> Int? {
        guard isExpanded else { return usual }
        return textSize.isAccessibilitySize ? nil : 50
    }

    /// An overview without its links (YouTube descriptions are full of them).
    static func strippingURLs(_ text: String) -> String {
        text.replacingOccurrences(of: "https?://\\S+", with: "", options: .regularExpression)
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func runtime(_ ticks: Int64) -> String {
        let seconds = ticks / 10_000_000
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        return hours > 0 ? String(localized: "\(hours)h \(minutes)m") : String(localized: "\(minutes) min")
    }

    /// "Ends at 9:41 PM" from now + what is left to watch; nil when nothing is.
    static func endsAt(_ item: BaseItemDto, now: Date = Date()) -> String? {
        guard let ticks = item.runTimeTicks, ticks > 0 else { return nil }
        let remaining = ticks - (item.userData?.playbackPositionTicks ?? 0)
        guard remaining > 0 else { return nil }
        return String(localized: "Ends at \(ClockTime.time(now.addingTimeInterval(Double(remaining) / 10_000_000)))")
    }

    static func codec(_ codec: String) -> String {
        let upper = codec.uppercased()
        switch upper {
        case "HEVC", "H265": return "HEVC"
        case "H264", "AVC": return "H.264"
        case "AC3": return "Dolby Digital"
        case "EAC3": return "Dolby Digital+"
        case "TRUEHD": return "Dolby TrueHD"
        case "DCA": return "DTS"
        default: return upper
        }
    }

    static func channels(_ channels: Int) -> String {
        switch channels {
        case 1: return String(localized: "Mono")
        case 2: return String(localized: "Stereo")
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(channels)ch"
        }
    }

    /// The asset with the format's wordmark, where there is one.
    static func audioLogoName(_ codec: String) -> String? {
        switch codec.uppercased() {
        case "AC3": return "DolbyDigital"
        case "EAC3": return "DolbyDigitalPlus"
        case "TRUEHD": return "DolbyTrueHD"
        case "DTS", "DCA": return "DTS"
        default: return nil
        }
    }
}
