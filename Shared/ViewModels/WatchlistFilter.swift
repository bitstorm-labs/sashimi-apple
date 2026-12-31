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
        case .all: ""
        case .available: ""
        }
    }

    /// What that button changes to.
    var other: WatchlistFilter { self == .all ? .available : .all }

    // Not filtering yet: only what the tests need to compile.
    func save(in defaults: UserDefaults) {}
    func shown(_ tiles: [WatchlistTile]) -> [WatchlistTile] { tiles }
    func isOffered(for tiles: [WatchlistTile]) -> Bool { false }
    func countLine(for tiles: [WatchlistTile]) -> String { ListText.titles(tiles.count) }
    static func spotlight(_ id: String?, in shown: [WatchlistTile]) -> WatchlistTile? { shown.first }
}
