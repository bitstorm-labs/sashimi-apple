import Foundation

/// The cards a Wrapped story can play, in order.
enum WrappedCard: CaseIterable, Equatable {
    case intro, time, count, showOfYear, topShows, movieOfYear, habits, summary
}

/// Which cards play, and when the entry points show.
enum WrappedPolicy {
    static func cards(for wrapped: Wrapped) -> [WrappedCard] {
        WrappedCard.allCases.filter { plays($0, wrapped) }
    }

    private static func plays(_ card: WrappedCard, _ wrapped: Wrapped) -> Bool {
        switch card {
        case .intro, .summary: true
        case .time: wrapped.totalSeconds > 0
        case .count: wrapped.episodes + wrapped.movies > 0
        case .showOfYear: wrapped.showOfYear != nil
        // A list of one would repeat the show of the year.
        case .topShows: wrapped.topShows.count >= 2
        case .movieOfYear: wrapped.movieOfYear != nil
        case .habits:
            wrapped.viewer != nil || wrapped.peakHour != nil || wrapped.biggestDay != nil || showsStreak(wrapped)
        }
    }

    static func showsStreak(_ wrapped: Wrapped) -> Bool {
        wrapped.longestStreakDays >= 2
    }

    /// Entry points show only for an open window and an eligible viewer; the
    /// server already reports `open` for admins.
    static func showsEntry(_ wrapped: Wrapped?) -> Bool {
        guard let wrapped else { return false }
        return wrapped.window.open && wrapped.eligible
    }

    /// Home's Wrapped row: the entry rule, unless hidden for this year here.
    static func showsHomeRow(_ wrapped: Wrapped?, dismissals: WrappedDismissals) -> Bool {
        guard let wrapped, showsEntry(wrapped) else { return false }
        return !dismissals.isDismissed(year: wrapped.year)
    }

    /// The Home row's cards: this year first, then the earlier years as the
    /// server sent them (newest first), each year once.
    static func rowYears(for wrapped: Wrapped) -> [Int] {
        var years = [wrapped.year]
        for year in wrapped.pastYears where !years.contains(year) {
            years.append(year)
        }
        return years
    }

    /// The card that takes the poster's colours: the show, else the movie. A
    /// title the server couldn't match has no id, hence no poster, so it must
    /// not shadow a matched one.
    static func posterCard(for wrapped: Wrapped) -> WrappedCard? {
        if let id = wrapped.showOfYear?.id, !id.isEmpty { return .showOfYear }
        if let id = wrapped.movieOfYear?.id, !id.isEmpty { return .movieOfYear }
        return nil
    }
}

/// Per-year, per-device hiding of Home's Wrapped row ("Hide Wrapped").
/// The key keeps its banner-era name, so a year already hidden stays hidden.
struct WrappedDismissals {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func key(year: Int) -> String {
        "wrappedDismissed.\(String(year))"
    }

    func isDismissed(year: Int) -> Bool {
        defaults.bool(forKey: Self.key(year: year))
    }

    func dismiss(year: Int) {
        defaults.set(true, forKey: Self.key(year: year))
    }
}
