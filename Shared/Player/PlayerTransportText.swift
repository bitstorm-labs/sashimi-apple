import CoreGraphics
import Foundation

/// The strings and tick positions the players' own transport bars show (mpv's
/// on Apple TV, and the iPhone, iPad and Mac player), apart from the views so
/// they are tested. Fed from `PlayerViewModel`, never from an engine.
enum PlayerTransportText {
    /// Far past any real runtime (over 30 years), and well inside `Int`.
    static let maxDisplayedSeconds: Double = 1_000_000_000

    /// "59:12" under an hour, "1:02:03" from one. Garbage reads as "0:00".
    static func elapsed(_ seconds: Double) -> String {
        // Clamped before the conversion: `Int(_:)` traps on a finite value
        // past Int's range, and a server can send any duration it likes.
        let total = seconds.isFinite ? Int(min(max(seconds, 0), maxDisplayedSeconds)) : 0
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

    /// Where each chapter starts, as a fraction of the bar. The opening
    /// chapter (at 0) and any past the end draw no tick.
    static func chapterFractions(_ chapters: [EngineChapter], duration: Double) -> [Double] {
        guard duration > 0 else { return [] }
        return chapters
            .map { $0.startSeconds / duration }
            .filter { $0 > 0 && $0 < 1 }
    }

    /// The chapter `seconds` is in: the last one starting at or before it,
    /// nil before the first chapter or with none. The hair of slack is for a
    /// seek to a chapter's start, which the player rounds to its own clock.
    static func chapterIndex(at seconds: Double, chapters: [EngineChapter]) -> Int? {
        chapters.lastIndex { $0.startSeconds <= seconds + 0.01 }
    }

    /// "Chapter 7 · The Beetles" for the chapter `seconds` is in.
    static func chapterLabel(at seconds: Double, chapters: [EngineChapter]) -> String? {
        chapterIndex(at: seconds, chapters: chapters).map { chapterName(index: $0, chapters: chapters) }
    }

    /// "Chapter 7 · The Beetles" (numbered from 1), or "Chapter 7" when it
    /// has no name. A file whose chapters are only numbered ("Chapter 7",
    /// "Part 7") shows that as it is, not the number twice.
    static func chapterName(index: Int, chapters: [EngineChapter]) -> String {
        let number = index + 1
        let title = chapters[index].title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if title.isEmpty { return String(localized: "Chapter \(number)") }
        if title.range(of: "^\\p{L}+ 0*\(number)$", options: .regularExpression) != nil { return title }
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

    /// Where a label centred under the playhead starts: centred on
    /// `headX`, nudged inward so it never runs past either end of the bar.
    static func labelOffset(headX: CGFloat, labelWidth: CGFloat, barWidth: CGFloat) -> CGFloat {
        let leading = headX - labelWidth / 2
        return min(max(leading, 0), max(barWidth - labelWidth, 0))
    }
}
