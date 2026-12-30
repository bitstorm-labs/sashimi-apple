import SwiftUI

/// What VoiceOver says on the SashimiTV screens (#943): one sentence per card,
/// programme and banner, with episodes and times in words.
extension SpokenText {
    /// A channel's card on Home. When the programme ends rather than the minutes
    /// left: those would be old by the time the card is read.
    static func channelCard(_ card: ChannelCard) -> String {
        guard let now = card.nowPlaying else {
            return joined([
                String(localized: "\(card.channel.name), off air"),
                card.channel.description ?? String(localized: "Back later")
            ])
        }
        let title = card.item.map(programmeTitle) ?? card.channel.name
        return joined([
            String(localized: "\(card.channel.name), now airing \(title)"),
            card.item.map(programmeDetail) ?? "",
            until(now.endUtc),
            card.nextItem.map { next(programmeTitle($0)) } ?? ""
        ])
    }

    /// A programme in the guide. `now` is the time there.
    static func programme(
        _ entry: GuideEntry, in row: GuideRow, now: Date, hasReminder: Bool = false, saysChannel: Bool = true
    ) -> String {
        let when: String
        if entry.isAiring(at: now) {
            // As on the block: a programme in its last minute has one left.
            let minutes = max(1, Int64((entry.endUtc.timeIntervalSince(now) / 60).rounded(.up)))
            let time = duration(minutes * 600_000_000) ?? ""
            when = String(localized: "now airing, \(time) left")
        } else {
            when = start(entry.startUtc, now: now)
        }
        return joined([
            saysChannel ? row.channel.name : "",
            row.title(for: entry),
            row.spokenSubtitle(for: entry) ?? "",
            when,
            entry.isNew ? String(localized: "NEW") : "",
            hasReminder ? String(localized: "Reminder set") : ""
        ])
    }

    /// The line under a programme's title on its own page.
    static func programmeTimes(_ entry: GuideEntry, in row: GuideRow) -> String {
        let item = row.items[entry.itemId]
        return joined([
            String(
                localized: "spoken programme times",
                defaultValue: "\(ClockTime.weekdayTime(entry.startUtc, wide: true)) to \(ClockTime.time(entry.endUtc))",
                comment: "VoiceOver: when a programme starts and ends. Saturday 18:00 to 19:30"
            ),
            row.spokenSubtitle(for: entry) ?? "",
            item?.officialRating ?? "",
            item?.communityRating.map(tmdbRating) ?? ""
        ])
    }

    /// The channel's banner over the picture.
    static func stationBanner(_ banner: PlayerViewModel.StationBanner, at date: Date = Date()) -> String {
        let left = banner.endsAt.map { $0.timeIntervalSince(banner.clock.time(at: date)) } ?? 0
        return joined([
            String(localized: "\(banner.channelName), now airing \(banner.title)"),
            banner.spokenDetail ?? "",
            banner.isNew ? String(localized: "NEW") : "",
            timeLeft(Int64(left * 10_000_000)) ?? "",
            banner.nextTitle.map(next) ?? "",
            banner.nextTitle == nil ? "" : banner.nextStartsAt.map(at) ?? "",
            pause(banner)
        ])
    }

    /// The banner as it comes up. Pausing brings it up too, and then only that
    /// is news.
    static func stationNews(_ banner: PlayerViewModel.StationBanner, at date: Date = Date()) -> String {
        banner.isPaused ? pause(banner) : stationBanner(banner, at: date)
    }

    private static func pause(_ banner: PlayerViewModel.StationBanner) -> String {
        joined([
            banner.isPaused ? String(localized: "Paused") : "",
            banner.minutesBehindLive > 0 ? String(localized: "\(banner.minutesBehindLive) min behind live") : ""
        ])
    }

    /// The card in a break. When it starts rather than the countdown, which
    /// would be read again every second.
    static func breakCard(_ card: PlayerViewModel.UpNext) -> String {
        joined([card.channelName, next(card.title), card.spokenDetail ?? "", at(card.startsAt)])
    }

    /// A reminder's banner. `now` is the time in the guide.
    static func reminder(_ reminder: StationReminders.Reminder, now: Date) -> String {
        let minutes = Int((reminder.startsAt.timeIntervalSince(now) / 60).rounded(.up))
        return joined([
            reminder.title,
            minutes > 0
                ? String(localized: "Starts in \(minutes) min on \(reminder.channelName)")
                : String(localized: "On now on \(reminder.channelName)")
        ])
    }

    /// A reminder in the list of them.
    static func reminderRow(_ reminder: StationReminders.Reminder) -> String {
        joined([reminder.title, ClockTime.weekdayTime(reminder.startsAt, wide: true), reminder.channelName])
    }

    /// "Season 2, Episode 4, Rain" or "from 2019"; empty when there is neither.
    static func programmeDetail(_ item: BaseItemDto) -> String {
        guard item.type == .episode else { return item.productionYear.map(releaseYear) ?? "" }
        return episode(item)
    }

    /// "Scheduled · 2 dayparts" without the dots, which are read out.
    static func withoutDots(_ text: String) -> String {
        joined(text.components(separatedBy: " · "))
    }

    private static func programmeTitle(_ item: BaseItemDto) -> String {
        item.type == .episode ? item.seriesName ?? item.name : item.name
    }

    /// "at 18:00" today, "Saturday 18:00" on any other day.
    private static func start(_ date: Date, now: Date) -> String {
        Calendar.current.isDate(date, inSameDayAs: now) ? at(date) : ClockTime.weekdayTime(date, wide: true)
    }

    private static func at(_ date: Date) -> String {
        let time = ClockTime.time(date)
        return String(localized: "at \(time)")
    }

    private static func until(_ date: Date) -> String {
        String(
            localized: "spoken programme end", defaultValue: "until \(ClockTime.time(date))",
            comment: "VoiceOver: when the programme now airing ends. until 18:30"
        )
    }

    private static func next(_ title: String) -> String {
        String(
            localized: "spoken next programme", defaultValue: "next: \(title)",
            comment: "VoiceOver: the programme after this one. next: Weather"
        )
    }
}

extension GuideRow {
    /// `subtitle(for:)` in words. "S2E4" is read letter by letter.
    func spokenSubtitle(for entry: GuideEntry) -> String? {
        guard let name = entry.name, !name.isEmpty else {
            return items[entry.itemId].map(SpokenText.programmeDetail)
        }
        guard entry.type == "Episode" else { return entry.productionYear.map(SpokenText.releaseYear) }
        return SpokenText.episode(
            season: entry.seasonNumber, number: entry.episodeNumber,
            // An episode without a series is already named by its title.
            name: name == title(for: entry) ? "" : name
        )
    }
}

extension View {
    /// Says a reminder as its banner comes up, but not from under a player or
    /// a page that covers the banner.
    func announcesReminder(_ reminder: StationReminders.Reminder, _ message: @escaping () -> String) -> some View {
        onChange(of: reminder.id, initial: true) {
            let root = UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
            guard root?.presentedViewController == nil else { return }
            Announcement.post(message(), waits: true)
        }
    }
}

extension BadgeColors {
    /// The guide's red "NEW" under white text: 4.9:1, it was 4:1 at most.
    static let newProgramme = Color(red: 0.87, green: 0.1, blue: 0.1)
}
