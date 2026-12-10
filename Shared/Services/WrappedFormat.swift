import Foundation

/// Copy for the Wrapped cards: sentence case, no exclamation marks, and the
/// year always printed through `String(year)`.
enum WrappedFormat {
    static func hours(_ seconds: Int, locale: Locale = .current) -> String {
        let hours = Int((Double(seconds) / 3600).rounded())
        if seconds >= 3600 { return "\(number(hours, locale)) \(hours == 1 ? "hour" : "hours")" }
        let minutes = max(1, Int((Double(seconds) / 60).rounded()))
        return "\(number(minutes, locale)) \(minutes == 1 ? "minute" : "minutes")"
    }

    static func daysLine(_ seconds: Int) -> String? {
        guard seconds >= 86_400 else { return nil }
        let days = Int((Double(seconds) / 86_400).rounded())
        return "That's \(days) \(days == 1 ? "day" : "days") of watching"
    }

    static func counts(episodes: Int, movies: Int, locale: Locale = .current) -> String {
        let eps = episodes > 0 ? "\(number(episodes, locale)) \(episodes == 1 ? "episode" : "episodes")" : nil
        let flicks = movies > 0 ? "\(number(movies, locale)) \(movies == 1 ? "movie" : "movies")" : nil
        switch (eps, flicks) {
        case let (eps?, flicks?): return "\(eps), plus \(flicks)"
        case let (eps?, nil): return eps
        case let (nil, flicks?): return flicks
        case (nil, nil): return ""
        }
    }

    static func shortHours(_ seconds: Int, locale: Locale = .current) -> String {
        if seconds < 3600 {
            return "\(number(max(1, Int((Double(seconds) / 60).rounded())), locale)) min"
        }
        return "\(number(Int((Double(seconds) / 3600).rounded()), locale)) h"
    }

    static func showDetail(seconds: Int, episodes: Int, locale: Locale = .current) -> String {
        "\(shortHours(seconds, locale: locale)) · \(number(episodes, locale)) \(episodes == 1 ? "episode" : "episodes")"
    }

    static func plays(_ count: Int, locale: Locale = .current) -> String {
        count == 1 ? "Watched once" : "Watched \(number(count, locale)) times"
    }

    static func since(_ isoDate: String, locale: Locale = .current) -> String? {
        monthDay(isoDate, locale: locale).map { "Since \($0)" }
    }

    static func hourOfDay(_ hour: Int, locale: Locale = .current) -> String {
        var parts = DateComponents()
        parts.hour = hour
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        guard let date = calendar.date(from: parts) else { return "\(hour):00" }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("j")
        let text = normalizeSpaces(formatter.string(from: date))
        return text.allSatisfy(\.isNumber) ? "\(text):00" : text
    }

    static func biggestDay(_ day: WrappedDay, locale: Locale = .current) -> String? {
        monthDay(day.date, locale: locale).map { "\($0) · \(shortHours(day.seconds, locale: locale))" }
    }

    static func streak(_ days: Int, locale: Locale = .current) -> String {
        "\(number(days, locale)) \(days == 1 ? "day" : "days")"
    }

    static func introTitle(year: Int) -> String {
        "Your \(String(year)), wrapped"
    }

    static func entryTitle(year: Int) -> String {
        "Your \(String(year)) Wrapped"
    }

    /// Home's Wrapped card (the row pinned above Continue Watching).
    static func homeCardTitle(year: Int) -> String {
        introTitle(year: year)
    }

    static let homeCardCaption = "See your year on Sashimi"

    // MARK: - Helpers

    private static func number(_ value: Int, _ locale: Locale) -> String {
        value.formatted(.number.locale(locale))
    }

    private static func monthDay(_ isoDate: String, locale: Locale) -> String? {
        let utc = TimeZone(identifier: "UTC")
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = utc
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: isoDate) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = utc
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return normalizeSpaces(formatter.string(from: date))
    }

    /// Newer ICU emits a narrow no-break space before AM/PM.
    private static func normalizeSpaces(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }
}
