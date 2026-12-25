import SwiftUI

/// What VoiceOver says for the cards on Home, in the library and in search
/// (#943). One sentence per card, the title first: read piece by piece, the
/// badges and symbols came before the name.
enum SpokenText {
    /// A poster: title, what it is, year, then what its badges show. Pass only
    /// what the card draws.
    static func poster(
        _ item: BaseItemDto,
        title: String,
        isPlayed: Bool,
        newCount: Int? = nil,
        isNew: Bool = false,
        quality: String? = nil,
        rating: Double? = nil
    ) -> String {
        var parts = [title]
        if let type = item.type { parts.append(type.displayName) }
        if let year = item.productionYear {
            // As text: a number is read with a thousands separator.
            parts.append(String(localized: "from \(String(year))", comment: "release year in a VoiceOver label"))
        }
        if isNew { parts.append(String(localized: "NEW")) }
        if let newCount, newCount >= 1 { parts.append(String(localized: "\(newCount) new")) }
        if let watched = percentWatched(item) { parts.append(watched) }
        if isPlayed { parts.append(String(localized: "watched")) }
        if item.userData?.isFavorite == true { parts.append(String(localized: "favorite")) }
        if let quality { parts.append(quality) }
        if let rating { parts.append(tmdbRating(rating)) }
        return joined(parts)
    }

    /// A Continue Watching card: title, episode, how much is left and how far in.
    static func continueWatching(_ item: BaseItemDto, title: String, isYouTube: Bool) -> String {
        var parts = [title]
        if item.type == .episode {
            parts.append(isYouTube ? item.name : episode(item))
        } else if let year = item.productionYear {
            parts.append(String(year))
        }
        if isYouTube { parts.append("YouTube") }
        if let total = item.runTimeTicks,
           let left = timeLeft(total - (item.userData?.playbackPositionTicks ?? 0)) {
            parts.append(left)
        }
        if let watched = percentWatched(item) { parts.append(watched) }
        return joined(parts)
    }

    /// "Season 2, Episode 4, The Name": "S2:E4" is read letter by letter.
    /// Without numbers, or with a date for one, the name alone.
    static func episode(_ item: BaseItemDto) -> String {
        guard !item.hasDatedEpisodeNumbers else { return item.name }
        var parts: [String] = []
        if let season = item.parentIndexNumber { parts.append(String(localized: "Season \(String(season))")) }
        if let number = item.indexNumber { parts.append(String(localized: "Episode \(String(number))")) }
        return joined(parts + [item.name])
    }

    /// "1 hour, 5 minutes left" for the card's "1h 5m left".
    static func timeLeft(_ ticks: Int64) -> String? {
        guard ticks > 0 else { return nil }
        let minutes = ticks / 600_000_000
        guard minutes > 0 else { return String(localized: "less than a minute left") }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.hour, .minute]
        guard let time = formatter.string(from: TimeInterval(minutes * 60)) else { return nil }
        return String(localized: "\(time) left", comment: "VoiceOver: time remaining, e.g. 1 hour, 5 minutes left")
    }

    static func tmdbRating(_ rating: Double) -> String {
        String(localized: "TMDB rating \(String(format: "%.1f", rating))")
    }

    /// "See All, Recently Added Movies": which row it opens. It starts with
    /// the words on screen, so Voice Control still finds it by them.
    static func seeAll(_ row: String) -> String {
        joined([String(localized: "See All"), row])
    }

    private static func percentWatched(_ item: BaseItemDto) -> String? {
        let percent = Int(item.progressPercent * 100)
        return percent > 0 ? String(localized: "\(percent)% watched") : nil
    }

    private static func joined(_ parts: [String]) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// Short messages that come and go on their own. VoiceOver isn't on them when
/// they appear, so they are said out loud (#943).
@MainActor
enum Announcement {
    #if DEBUG
    /// Tests listen here instead of to VoiceOver.
    static var testObserver: ((String) -> Void)?
    #endif

    static func post(_ message: String) {
        #if DEBUG
        testObserver?(message)
        #endif
        var spoken = AttributedString(message)
        // Else the card taking focus as the message appears talks over it.
        spoken.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(spoken).post()
    }

    /// How long a message stays up. With VoiceOver on, long enough to hear it
    /// and find its button.
    static func visibleFor(_ usual: Duration, voiceOver: Bool = UIAccessibility.isVoiceOverRunning) -> Duration {
        voiceOver ? max(usual, .seconds(15)) : usual
    }
}

extension View {
    /// Says `message` each time it changes to a new one.
    func announces(_ message: String?) -> some View {
        onChange(of: message, initial: true) { _, message in
            if let message, !message.isEmpty { Announcement.post(message) }
        }
    }
}

/// The blue behind white badge text ("3 new", "NEW"), dark enough to read:
/// 4.6:1. They were 3.6:1 and 3.9:1 (#943).
enum BadgeColors {
    static let newCount = Color(red: 0.25, green: 0.475, blue: 0.63)
    static let new = Color(red: 0.215, green: 0.43, blue: 0.89)
}
