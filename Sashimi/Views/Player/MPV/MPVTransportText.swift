import Foundation

/// The strings and tick positions the mpv transport bar shows, apart from the
/// view so they are tested. Fed from `PlayerViewModel`, never from an engine.
enum MPVTransportText {
    /// "59:12" under an hour, "1:02:03" from one. Garbage reads as "0:00".
    static func elapsed(_ seconds: Double) -> String {
        let total = seconds.isFinite ? Int(max(seconds, 0)) : 0
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// "−1:37:40": the time left, with a real minus sign (U+2212).
    static func remaining(position: Double, duration: Double) -> String {
        "\u{2212}" + elapsed(max(duration - position, 0))
    }

    /// "Ends at 10:42 PM": now plus the time left at the current speed.
    static func endsAt(now: Date, position: Double, duration: Double, rate: Float, use24Hour: Bool) -> String {
        let speed = rate > 0 ? Double(rate) : 1
        let left = max(duration - position, 0) / speed
        let time = ClockTime.time(now.addingTimeInterval(left), style: ClockTime.Style(use24Hour: use24Hour))
        return String(localized: "Ends at \(time)")
    }

    /// Where each chapter starts, as a fraction of the bar. The opening
    /// chapter (at 0) and any past the end draw no tick.
    static func chapterFractions(_ chapters: [EngineChapter], duration: Double) -> [Double] {
        guard duration > 0 else { return [] }
        return chapters
            .map { $0.startSeconds / duration }
            .filter { $0 > 0 && $0 < 1 }
    }

    /// Mockup 2's label under the bar while scrubbing: "Chapter 7 · The
    /// Beetles" for the last chapter starting at or before `seconds`
    /// (numbered from 1), "Chapter 7" when it has no name, nil before the
    /// first chapter or with none.
    static func chapterLabel(at seconds: Double, chapters: [EngineChapter]) -> String? {
        guard let index = chapters.lastIndex(where: { $0.startSeconds <= seconds }) else { return nil }
        let number = index + 1
        let title = chapters[index].title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if title.isEmpty { return String(localized: "Chapter \(number)") }
        return String(localized: "Chapter \(number) · \(title)",
                      comment: "Player scrub: chapter number and chapter name, e.g. Chapter 7 · The Beetles")
    }

    /// An episode: the series name, then "S2 · E5 · Name". A YouTube upload
    /// (Pinchflat's year-and-counter numbering) shows its name alone. A
    /// movie: its name, no second line.
    static func titleLines(for item: BaseItemDto) -> (title: String, subtitle: String?) {
        guard item.type == .episode else { return (item.name, nil) }
        let series = item.seriesName ?? item.name
        if !PlayerInfoText.isYouTubeEpisode(item),
           let season = item.parentIndexNumber, let episode = item.indexNumber {
            return (series, String(localized: "S\(season) · E\(episode) · \(item.name)",
                                   comment: "Player: season, episode and episode name, e.g. S2 · E5 · Pilot"))
        }
        return (series, series == item.name ? nil : item.name)
    }
}
