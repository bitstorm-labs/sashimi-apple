import Foundation

enum WatchlistKind: String, Codable, Sendable {
    case movie = "Movie"
    case series = "Series"

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let kind = Self.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(raw) == .orderedSame }) else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath, debugDescription: "Unknown watchlist kind \(raw)"))
        }
        self = kind
    }
}

extension WatchlistKind: CaseIterable {}

extension KeyedDecodingContainer {
    /// An array whose unreadable elements (a kind this client doesn't know)
    /// are skipped, so one odd entry doesn't blank the whole page.
    func decodeLossy<Element: Decodable>(_ type: [Element].Type, forKey key: Key) throws -> [Element] {
        var list = try nestedUnkeyedContainer(forKey: key)
        var elements: [Element] = []
        while !list.isAtEnd {
            if let element = try? list.decode(Element.self) {
                elements.append(element)
            } else {
                // A failed decode doesn't advance; consume the element.
                _ = try list.decode(SkippedElement.self)
            }
        }
        return elements
    }
}

extension KeyedDecodingContainer {
    /// `decodeLossy`, with a missing or null key reading as no elements.
    func decodeLossyIfPresent<Element: Decodable>(_ type: [Element].Type, forKey key: Key) throws -> [Element] {
        guard contains(key), try !decodeNil(forKey: key) else { return [] }
        return try decodeLossy(type, forKey: key)
    }
}

private struct SkippedElement: Decodable {}

struct WatchlistIds: Hashable, Sendable {
    var tmdb: String?
    var tvdb: String?
    var imdb: String?

    init(tmdb: String? = nil, tvdb: String? = nil, imdb: String? = nil) {
        self.tmdb = tmdb
        self.tvdb = tvdb
        self.imdb = imdb
    }

    init(providerIds: [String: String]?) {
        func value(_ key: String) -> String? {
            let found = providerIds?.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
            return found?.isEmpty == false ? found : nil
        }
        self.init(tmdb: value("Tmdb"), tvdb: value("Tvdb"), imdb: value("Imdb"))
    }

    var isEmpty: Bool { tmdb == nil && tvdb == nil && imdb == nil }

    /// True when any id present on both sides is equal (imdb ignores case).
    func agrees(with other: WatchlistIds) -> Bool {
        if let a = tmdb, let b = other.tmdb, a == b { return true }
        if let a = tvdb, let b = other.tvdb, a == b { return true }
        if let a = imdb, let b = other.imdb, a.caseInsensitiveCompare(b) == .orderedSame { return true }
        return false
    }
}

struct PlexLink: Decodable, Equatable, Sendable {
    let username: String
    let needsReconnect: Bool
}

struct WatchlistEntry: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let kind: WatchlistKind
    let title: String
    let year: Int?
    let posterURL: URL?
    let ids: WatchlistIds
    let addedAt: Date?
    let itemId: String?

    private enum CodingKeys: String, CodingKey {
        case id, title, year, addedAt, itemId
        case kind = "type"
        case posterURL = "posterUrl"
        case tmdbId, tvdbId, imdbId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(WatchlistKind.self, forKey: .kind)
        title = try c.decode(String.self, forKey: .title)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        posterURL = RemoteImageURL.parse(try c.decodeIfPresent(String.self, forKey: .posterURL))
        ids = WatchlistIds(
            tmdb: try c.decodeIfPresent(String.self, forKey: .tmdbId),
            tvdb: try c.decodeIfPresent(String.self, forKey: .tvdbId),
            imdb: try c.decodeIfPresent(String.self, forKey: .imdbId))
        // An unreadable date must not cost the whole entry.
        let rawDate = try? c.decodeIfPresent(String.self, forKey: .addedAt)
        addedAt = rawDate.flatMap(WatchlistJSON.date(from:))
        itemId = try c.decodeIfPresent(String.self, forKey: .itemId)
    }

    init(id: String, kind: WatchlistKind, title: String, year: Int? = nil, posterURL: URL? = nil,
         ids: WatchlistIds, addedAt: Date? = nil, itemId: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.year = year
        self.posterURL = posterURL
        self.ids = ids
        self.addedAt = addedAt
        self.itemId = itemId
    }
}

struct WatchlistResponse: Decodable, Equatable, Sendable {
    let plex: PlexLink?
    let cardDismissed: Bool
    let entries: [WatchlistEntry]
    /// True once the person disconnected Plex themselves; auto-link then stays out.
    /// Plugins before 0.2.2 don't say, which reads as false.
    let plexOptedOut: Bool

    private enum CodingKeys: String, CodingKey { case plex, cardDismissed, entries, plexOptedOut }

    init(plex: PlexLink?, cardDismissed: Bool, entries: [WatchlistEntry], plexOptedOut: Bool = false) {
        self.plex = plex
        self.cardDismissed = cardDismissed
        self.entries = entries
        self.plexOptedOut = plexOptedOut
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plex = try c.decodeIfPresent(PlexLink.self, forKey: .plex)
        cardDismissed = try c.decode(Bool.self, forKey: .cardDismissed)
        entries = try c.decodeLossy([WatchlistEntry].self, forKey: .entries)
        plexOptedOut = try c.decodeIfPresent(Bool.self, forKey: .plexOptedOut) ?? false
    }
}

struct WatchlistAddResponse: Decodable, Equatable, Sendable {
    let entry: WatchlistEntry
    let added: Bool
}

struct NewWatchlistEntry: Encodable, Equatable, Sendable {
    let type: WatchlistKind
    let title: String
    let year: Int?
    let posterUrl: String?
    let tmdbId: String?
    let tvdbId: String?
    let imdbId: String?
}

enum WatchlistJSON {
    /// Lower-cases each key's first letter so the camelCase contract and
    /// Jellyfin's PascalCase default output both decode.
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom { keys in
            let key = keys[keys.count - 1]
            let name = key.stringValue
            guard key.intValue == nil, let first = name.first else { return key }
            return AnyKey(stringValue: first.lowercased() + name.dropFirst()) ?? key
        }
        return decoder
    }

    static func encoder() -> JSONEncoder { JSONEncoder() }

    private static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plainFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// ISO-8601 with or without fractional seconds; nil when unreadable.
    static func date(from string: String) -> Date? {
        fractionalFormatter.date(from: string) ?? plainFormatter.date(from: string)
    }

    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

/// How the plugin answered a request to link a Plex account.
enum PlexLinkResult: Equatable, Sendable {
    case linked(PlexLink)
    /// Plex refused the token (422).
    case rejected
    /// This Watchlist is already linked to another Plex account (409).
    /// `newUsername` is nil from a plugin that doesn't say who the new one is.
    case conflict(currentUsername: String, newUsername: String?)
    /// The server couldn't reach plex.tv (any 5xx). Not a verdict on the token.
    case plexUnreachable
}
