import Foundation

/// `GET /SashimiLists/Wrapped`: the viewer's year in review. Names are pinned
/// camelCase by the server contract, so a plain `JSONDecoder` reads it.
struct Wrapped: Decodable, Equatable, Sendable {
    let year: Int
    let window: WrappedWindow
    let preview: Bool
    let eligible: Bool
    /// yyyy-MM-dd of the first play counted.
    let since: String?
    let totalSeconds: Int
    let episodes: Int
    let movies: Int
    let showOfYear: WrappedShowOfYear?
    let topShows: [WrappedTitle]
    let movieOfYear: WrappedMovieOfYear?
    let topGenre: String?
    let viewerType: String?
    let peakHour: Int?
    let biggestDay: WrappedDay?
    let longestStreakDays: Int
    /// The viewer's earlier years with a Wrapped, newest first. Empty from a
    /// server before Sashimi Lists 0.5.0.0, which doesn't send it.
    let pastYears: [Int]

    /// Nil for a type this app doesn't know, so a new server value hides a label, not the feature.
    var viewer: WrappedViewerType? {
        viewerType.flatMap(WrappedViewerType.init(rawValue:))
    }

    private enum CodingKeys: String, CodingKey {
        case year, window, preview, eligible, since, totalSeconds, episodes, movies, showOfYear, topShows
        case movieOfYear, topGenre, viewerType, peakHour, biggestDay, longestStreakDays, pastYears
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        year = try values.decode(Int.self, forKey: .year)
        window = try values.decode(WrappedWindow.self, forKey: .window)
        preview = try values.decodeIfPresent(Bool.self, forKey: .preview) ?? false
        eligible = try values.decodeIfPresent(Bool.self, forKey: .eligible) ?? false
        since = try values.decodeIfPresent(String.self, forKey: .since)
        totalSeconds = try values.decodeIfPresent(Int.self, forKey: .totalSeconds) ?? 0
        episodes = try values.decodeIfPresent(Int.self, forKey: .episodes) ?? 0
        movies = try values.decodeIfPresent(Int.self, forKey: .movies) ?? 0
        showOfYear = try values.decodeIfPresent(WrappedShowOfYear.self, forKey: .showOfYear)
        topShows = try values.decodeIfPresent([WrappedTitle].self, forKey: .topShows) ?? []
        movieOfYear = try values.decodeIfPresent(WrappedMovieOfYear.self, forKey: .movieOfYear)
        topGenre = try values.decodeIfPresent(String.self, forKey: .topGenre)
        viewerType = try values.decodeIfPresent(String.self, forKey: .viewerType)
        peakHour = try values.decodeIfPresent(Int.self, forKey: .peakHour)
        biggestDay = try values.decodeIfPresent(WrappedDay.self, forKey: .biggestDay)
        longestStreakDays = try values.decodeIfPresent(Int.self, forKey: .longestStreakDays) ?? 0
        pastYears = try values.decodeIfPresent([Int].self, forKey: .pastYears) ?? []
    }
}

/// When Wrapped is open, as yyyy-MM-dd dates.
struct WrappedWindow: Decodable, Equatable, Sendable {
    let opens: String
    let closes: String
    let open: Bool
}

struct WrappedShowOfYear: Decodable, Equatable, Sendable {
    let id: String?
    let name: String
    let seconds: Int
    let episodes: Int
}

struct WrappedTitle: Decodable, Equatable, Sendable {
    let id: String?
    let name: String
    let seconds: Int
}

struct WrappedMovieOfYear: Decodable, Equatable, Sendable {
    let id: String?
    let name: String
    let plays: Int
}

struct WrappedDay: Decodable, Equatable, Sendable {
    /// yyyy-MM-dd.
    let date: String
    let seconds: Int
}

enum WrappedViewerType: String, Sendable {
    case earlyBird = "early_bird"
    case daytime
    case primeTime = "prime_time"
    case nightOwl = "night_owl"

    var label: String {
        switch self {
        case .earlyBird: String(localized: "Early bird")
        case .daytime: String(localized: "Daytime viewer")
        case .primeTime: String(localized: "Prime-time viewer")
        case .nightOwl: String(localized: "Night owl")
        }
    }
}
