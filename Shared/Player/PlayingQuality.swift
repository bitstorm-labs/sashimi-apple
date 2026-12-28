import Foundation

/// A high dynamic range, best first. The names are the brands' own and are
/// not translated.
enum PictureRange: String, CaseIterable {
    case dolbyVision = "Dolby Vision"
    case hdr10Plus = "HDR10+"
    case hdr10 = "HDR10"
    case hlg = "HLG"

    /// What a stream of Jellyfin's `VideoRangeType` can be shown as, best
    /// first: Dolby Vision falls back to its base layer. Empty for SDR.
    static func ranges(ofType type: String?) -> [PictureRange]? {
        switch type {
        case "DOVI": return [.dolbyVision]
        case "DOVIWithHDR10", "DOVIWithEL": return [.dolbyVision, .hdr10]
        case "DOVIWithHDR10Plus", "DOVIWithELHDR10Plus": return [.dolbyVision, .hdr10Plus, .hdr10]
        case "DOVIWithHLG": return [.dolbyVision, .hlg]
        case "DOVIWithSDR": return [.dolbyVision]
        case "HDR10Plus": return [.hdr10Plus, .hdr10]
        case "HDR10": return [.hdr10]
        case "HLG": return [.hlg]
        case "SDR": return []
        default: return nil
        }
    }
}

/// What the player itself reports of the stream it is playing. Nil: it
/// doesn't say (yet).
struct PlayerReading: Equatable {
    var width: Int?
    var height: Int?
    /// What the picture can be shown as, best first; empty is SDR.
    var ranges: [PictureRange]?
    /// Four characters, "ec-3".
    var audioCodec: String?
    var isAtmos = false
    var channels: Int?
}

/// Everything `PlayingBadges.make` decides from.
struct PlayingFacts {
    /// What the server did to a track on its way here.
    enum Delivery { case untouched, converted, unknown }

    var engine: PlaybackEngineKind = .avFoundation
    var player = PlayerReading()
    var video: Delivery = .unknown
    var audio: Delivery = .unknown
    /// The file's own tracks; the audio one is the track being played.
    var sourceVideo: MediaStream?
    var sourceAudio: MediaStream?
    /// The size and channels the server says it converts to.
    var outputWidth: Int?
    var outputHeight: Int?
    var outputChannels: Int?
    /// The ranges this device is able to show on the screen in use, now.
    var display: Set<PictureRange> = []
    var speed: Float = 1
}

/// The short line under the player's clock: "4K · Dolby Vision · Atmos · 1.5×".
///
/// The rules, the same in every Sashimi app. The line says what the viewer
/// gets, never what the file holds, and leaves out what isn't known:
/// 1. Resolution: the size the player decodes. Until it says, the server's
///    output size, or the file's if the video is untouched.
/// 2. Range: the best one that both the stream carries and the screen shows.
///    The stream's is what the player reports; until it says, the file's if
///    the video is untouched. mpv counts for what it puts out after its own
///    tone mapping, so never for Dolby Vision. SDR says nothing.
/// 3. Sound: `Atmos` only if the Atmos track itself arrives: the player sees
///    it, or the file's track is Atmos in E-AC-3 and untouched. mpv decodes
///    to plain channels, so never there. Otherwise the channels: what mpv
///    sends to the device; for Apple's player the channels of the track that
///    arrives (it doesn't say how the device mixes them).
/// 4. Speed: only when it isn't 1×.
/// A sleep timer would come last; the Apple app has none.
struct PlayingBadges: Equatable {
    enum Sound: Equatable { case atmos, channels(Int) }

    var resolution: String?
    var range: PictureRange?
    var sound: Sound?
    var speed: Float?

    static func make(for facts: PlayingFacts) -> PlayingBadges {
        PlayingBadges(
            resolution: resolution(facts),
            range: range(facts),
            sound: sound(facts),
            speed: facts.speed > 0 && abs(facts.speed - 1) > 0.001 ? facts.speed : nil
        )
    }

    private static func resolution(_ facts: PlayingFacts) -> String? {
        if let read = resolutionName(width: facts.player.width, height: facts.player.height) { return read }
        if facts.video == .untouched {
            return resolutionName(width: facts.sourceVideo?.width, height: facts.sourceVideo?.height)
        }
        return resolutionName(width: facts.outputWidth, height: facts.outputHeight)
    }

    private static func range(_ facts: PlayingFacts) -> PictureRange? {
        var ranges = facts.player.ranges
        if ranges == nil, facts.engine != .mpv, facts.video == .untouched {
            ranges = PictureRange.ranges(ofType: facts.sourceVideo?.videoRangeType)
        }
        return ranges?.first { facts.display.contains($0) }
    }

    private static func sound(_ facts: PlayingFacts) -> Sound? {
        if facts.engine == .mpv { return named(facts.player.channels) }
        let source = facts.audio == .untouched ? facts.sourceAudio : nil
        let codec = (facts.player.audioCodec ?? source?.codec)?.lowercased() ?? ""
        let sourceIsAtmos = source?.profile?.lowercased().contains("atmos") == true
        if facts.player.isAtmos || (sourceIsAtmos && ["ec-3", "eac3"].contains(codec)) { return .atmos }
        return named(facts.player.channels ?? source?.channels ?? (facts.audio == .converted ? facts.outputChannels : nil))
    }

    /// Only layouts with a name people know.
    private static func named(_ channels: Int?) -> Sound? {
        channels.flatMap { [1, 2, 6, 7, 8].contains($0) ? .channels($0) : nil }
    }

    /// By the long side first: a wide film (3840×1600) is 4K. Portrait video
    /// is named as the same video lying down.
    static func resolutionName(width: Int?, height: Int?) -> String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        let long = max(width, height), short = min(width, height)
        if long >= 3200 || short >= 2160 { return "4K" }
        if long >= 2400 || short >= 1440 { return "1440p" }
        if long >= 1800 || short >= 1080 { return "1080p" }
        if long >= 1200 || short >= 720 { return "720p" }
        return "\(short)p"
    }
}

// MARK: - Text

extension PlayingBadges {
    /// How much of the line is shown: where it is too long, the sound goes
    /// first, then the range.
    enum Detail: CaseIterable { case full, withoutSound, withoutRange }

    /// "4K · HDR10 · 5.1"; nil with nothing to say.
    func text(_ detail: Detail = .full) -> String? {
        let parts = [
            resolution,
            detail == .withoutRange ? nil : range?.rawValue,
            detail == .full ? sound.map(Self.soundText) : nil,
            speed.map { String(format: "%g×", Double($0)) }
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The whole line in words, for VoiceOver.
    var spoken: String {
        var parts = [resolution, range?.rawValue].compactMap { $0 }
        switch sound {
        case .atmos: parts.append("Dolby Atmos")
        case .channels(let count) where count > 2:
            parts.append(String(localized: "\(Self.soundText(.channels(count))) surround sound",
                                comment: "VoiceOver, player: the sound being played, e.g. 5.1 surround sound"))
        case .channels(let count): parts.append(Self.soundText(.channels(count)))
        case nil: break
        }
        if let speed {
            parts.append(String(localized: "Speed \(Double(speed).formatted())",
                                comment: "VoiceOver, player: the playback speed, e.g. Speed 1.5"))
        }
        return parts.joined(separator: ", ")
    }

    private static func soundText(_ sound: Sound) -> String {
        switch sound {
        case .atmos: return "Atmos"
        case .channels(7): return "6.1"
        case .channels(let count): return AudioTrackLabels.channelsName(count)
        }
    }
}
