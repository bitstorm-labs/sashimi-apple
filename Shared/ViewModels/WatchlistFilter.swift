import Foundation

/// Which titles the Watchlist page shows (#1267): all of them, or only those
/// on the Jellyfin server in use. The page keeps every title; this only picks
/// from them, so nothing is loaded again to change it.
enum WatchlistFilter: String, CaseIterable, Identifiable {
    case all, available

    /// This device's own choice, for every account on it. Not a synced setting.
    static let defaultsKey = "watchlistFilter"

    var id: Self { self }

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .available: String(localized: "Available")
        }
    }

    /// Apple TV's one button: what pressing it does.
    var switchTitle: String {
        switch self {
        case .all: String(localized: "Available Only")
        case .available: String(localized: "Show All")
        }
    }

    /// What that button changes to.
    var other: WatchlistFilter { self == .all ? .available : .all }

    static func saved(in defaults: UserDefaults) -> WatchlistFilter {
        defaults.string(forKey: defaultsKey).flatMap(WatchlistFilter.init(rawValue:)) ?? .all
    }

    func save(in defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }

    /// The titles to show, in the server's order.
    func shown(_ tiles: [WatchlistTile]) -> [WatchlistTile] {
        self == .all ? tiles : tiles.filter(\.isAvailable)
    }

    /// Whether the page offers the choice: there is something to tell apart,
    /// or Available is on and has to be possible to turn off.
    func isOffered(for tiles: [WatchlistTile]) -> Bool {
        guard !tiles.isEmpty else { return false }
        return self == .available || (tiles.contains(where: \.isAvailable) && !tiles.allSatisfy(\.isAvailable))
    }

    /// "12 titles", or "5 of 12 titles" while only some are asked for.
    func countLine(for tiles: [WatchlistTile]) -> String {
        self == .all || tiles.isEmpty
            ? ListText.titles(tiles.count)
            : ListText.titles(shown(tiles).count, of: tiles.count)
    }

    /// The title the Spotlight shows: the one it was on while that is shown,
    /// else the first.
    static func spotlight(_ id: String?, in shown: [WatchlistTile]) -> WatchlistTile? {
        shown.first { $0.id == id } ?? shown.first
    }
}
