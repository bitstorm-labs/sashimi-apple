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
        if let year = item.productionYear { parts.append(releaseYear(year)) }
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
        episode(season: item.parentIndexNumber, number: item.indexNumber, name: item.name)
    }

    static func episode(season: Int?, number: Int?, name: String) -> String {
        if let season, let number, BaseItemDto.isDatedEpisode(season: season, episode: number) { return name }
        var parts: [String] = []
        if let season { parts.append(String(localized: "Season \(String(season))")) }
        if let number { parts.append(String(localized: "Episode \(String(number))")) }
        return joined(parts + [name])
    }

    /// "from 2019".
    static func releaseYear(_ year: Int) -> String {
        // As text: a number is read with a thousands separator.
        String(
            localized: "spoken release year", defaultValue: "from \(String(year))",
            comment: "VoiceOver: the year a title came out. from 2019"
        )
    }

    /// An episode's card on a title page: number, name, then what the card
    /// shows. `isCurrent` is the one Play starts, or the one the page is for.
    static func episodeCard(
        _ item: BaseItemDto,
        isYouTube: Bool,
        isCurrent: Bool,
        showsDate: Bool = false,
        isDownloaded: Bool = false,
        isWaitingToSync: Bool = false
    ) -> String {
        var parts: [String] = []
        if !isYouTube, !item.hasDatedEpisodeNumbers, let number = item.indexNumber {
            parts.append(String(localized: "Episode \(String(number))"))
        }
        parts.append(item.name)
        if showsDate, let date = DateFormatting.formatLongDate(item.premiereDate) { parts.append(date) }
        if let length = item.runTimeTicks.flatMap(duration) { parts.append(length) }
        if item.userData?.played == true {
            parts.append(String(localized: "watched"))
        } else if let watched = percentWatched(item) {
            parts.append(watched)
        }
        if isDownloaded { parts.append(String(localized: "Downloaded")) }
        if isWaitingToSync { parts.append(String(localized: "Progress will sync when online")) }
        if isCurrent { parts.append(String(localized: "current episode")) }
        return joined(parts)
    }

    /// A title on a person's page. `servers`: only when the row names them.
    static func filmography(_ item: BaseItemDto, rating: Double?, quality: String?, servers: [String]) -> String {
        var parts = [item.displayTitle]
        if let year = item.displayYear { parts.append(String(year)) }
        if let type = item.type { parts.append(type == .series ? String(localized: "Show") : type.displayName) }
        if let certificate = item.officialRating { parts.append(certificate) }
        if let rating { parts.append(tmdbRating(rating)) }
        if let quality { parts.append(quality) }
        return joined(parts + servers)
    }

    /// "1 hour, 5 minutes left" for the card's "1h 5m left".
    static func timeLeft(_ ticks: Int64) -> String? {
        guard ticks > 0 else { return nil }
        guard ticks >= 600_000_000 else { return String(localized: "less than a minute left") }
        guard let time = duration(ticks) else { return nil }
        return String(localized: "\(time) left", comment: "VoiceOver: time remaining, e.g. 1 hour, 5 minutes left")
    }

    /// "1 hour, 5 minutes"; nil under a minute.
    static func duration(_ ticks: Int64) -> String? {
        let minutes = ticks / 600_000_000
        guard minutes > 0 else { return nil }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.hour, .minute]
        return formatter.string(from: TimeInterval(minutes * 60))
    }

    /// "1 hour, 2 minutes, 9 seconds of 2 hours, 14 minutes"; without a known
    /// length, the first part alone.
    @MainActor static func position(_ seconds: Double, of length: Double) -> String {
        func words(_ seconds: Double) -> String { positionFormatter.string(from: max(0, seconds).rounded(.down)) ?? "" }
        guard length > 0 else { return words(seconds) }
        return String(
            localized: "spoken playback position", defaultValue: "\(words(seconds)) of \(words(length))",
            comment: "VoiceOver: how far in, and the title's length. 12 minutes, 40 seconds of 45 minutes"
        )
    }

    /// Kept: the player's bar asks at every redraw.
    @MainActor private static let positionFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.calendar = .autoupdatingCurrent
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.zeroFormattingBehavior = .dropAll
        return formatter
    }()

    /// The tomato is read as "tomato".
    static func criticRating(_ percent: Int) -> String { "Rotten Tomatoes \(percent)%" }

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

    static func joined(_ parts: [String]) -> String {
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

    /// `waits`: after what is being said, for news that is no answer to a press
    /// (results while you type). Otherwise it goes first, or the card taking
    /// focus as the message appears talks over it.
    static func post(_ message: String, waits: Bool = false) {
        #if DEBUG
        testObserver?(message)
        #endif
        var spoken = AttributedString(message)
        spoken.accessibilitySpeechAnnouncementPriority = waits ? .low : .high
        AccessibilityNotification.Announcement(spoken).post()
    }

    /// How long a message stays up. With VoiceOver on, long enough to hear it
    /// and find its button.
    static func visibleFor(_ usual: Duration, voiceOver: Bool = UIAccessibility.isVoiceOverRunning) -> Duration {
        voiceOver ? max(usual, .seconds(15)) : usual
    }
}

extension View {
    /// A drawn switch (a tick in a circle): its name, and on or off (#943).
    func spokenSwitch(_ name: String, isOn: Bool) -> some View {
        accessibilityLabel(name)
            .accessibilityValue(isOn ? String(localized: "On", comment: "a switch is on") : String(localized: "Off"))
            .accessibilityAddTraits(.isToggle)
    }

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
    /// The 4K badge: the logo purple a shade darker under white text, 4.6:1
    /// (it was 4.1:1); Plex gold as it is, under dark text.
    static func fourK(for kind: ServerKind) -> Color {
        kind == .jellyfin ? Color(red: 0.695, green: 0.215, blue: 0.875) : ServerAccent.logoColor(for: kind)
    }
}
