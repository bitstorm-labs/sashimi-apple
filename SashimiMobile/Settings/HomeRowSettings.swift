import Foundation
import os
import SwiftUI

private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "HomeRowSettings")

enum HomeRowType: String, Codable, Identifiable, CaseIterable {
    case continueWatching = "continue_watching"
    /// Seerr requests (#861). A saved order without it gets it right after
    /// Continue Watching, where Home drew it before it was a row. The raw
    /// value must never change once shipped.
    case requests
    // Added after release. loadRows() appends any built-in the saved config
    // lacks, so existing users gain the row without a bespoke migration, and
    // the raw value must never change once shipped.
    case channels

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .continueWatching: return String(localized: "Continue Watching")
        case .requests: return String(localized: "Requests")
        case .channels: return "SashimiTV"
        }
    }
}

struct HomeRowConfig: Codable, Identifiable, Equatable {
    let type: HomeRowConfigType
    var isEnabled: Bool

    var id: String {
        switch type {
        case .builtIn(let rowType): return rowType.rawValue
        case .library(let id, _): return id
        case .list(let id, _): return Self.listRowKey(id)
        }
    }

    var displayName: String {
        switch type {
        case .builtIn(let rowType): return rowType.displayName
        case .library(_, let name): return String(localized: "Recently Added \(name)")
        case .list(_, let title): return title
        }
    }

    var isLibrary: Bool {
        if case .library = type { return true }
        return false
    }

    static func listRowKey(_ listId: String) -> String { "list_\(listId)" }
}

enum HomeRowConfigType: Codable, Equatable {
    case builtIn(HomeRowType)
    case library(id: String, name: String)
    /// A subscribed shared list; `title` is "From <name>: <list>". Added
    /// after release: older saved configs simply have none.
    case list(id: String, title: String)
}

@MainActor
final class HomeRowSettings: ObservableObject {
    static let shared = HomeRowSettings()

    @Published var rows: [HomeRowConfig] = []
    /// Where Lists and the menu-only libraries sit among the rows in the
    /// iPad/Mac side menu (#841): `SideMenuOrder` keys, nil until the user
    /// moves anything. Per server, like `rows`; kept apart from them so Home
    /// (and iPhone's Row Order) never sees those entries.
    @Published private(set) var sideMenuOrder: [String]?

    /// Pre-multi-server installs saved one unscoped list; it seeds a server
    /// that has no list of its own yet.
    private static let legacyKey = "homeRowOrder"

    /// Where a saved server entry's rows are. The unscoped list is among
    /// them so that it seeds only accounts it was there for, never one added
    /// later (`SettingsSyncAccounts`).
    static func rowKeys(serverID: String) -> [String] {
        [legacyKey, "\(legacyKey).\(serverID)", "\(legacyKey).\(serverID).unlisted"]
    }

    /// Library ids belong to one server, so each server keeps its own list:
    /// sharing one let a switch prune the other server's rows (apple#422).
    private(set) var serverID: String?

    private var userDefaultsKey: String {
        serverID.map { "\(Self.legacyKey).\($0)" } ?? Self.legacyKey
    }

    /// Library rows saved for this server that it doesn't list now, by id:
    /// Music, hidden since #1163, or one the account lost. They stay saved in
    /// their places but aren't in `rows`, so nothing draws or lists them.
    private var unlistedDefaultsKey: String { "\(userDefaultsKey).unlisted" }

    static let sideMenuOrderKey = "sideMenuOrder"

    private var sideMenuOrderDefaultsKey: String {
        serverID.map { "\(Self.sideMenuOrderKey).\($0)" } ?? Self.sideMenuOrderKey
    }

    private init() {
        serverID = SessionManager.shared.activeServerId
        loadRows()
    }

    /// Switches to `serverID`'s saved rows; a no-op for the current server.
    func use(serverID: String?) {
        guard serverID != self.serverID else { return }
        self.serverID = serverID
        loadRows()
    }

    func loadRows() {
        let defaults = UserDefaults.standard
        sideMenuOrder = defaults.stringArray(forKey: sideMenuOrderDefaultsKey)
        if let data = defaults.data(forKey: userDefaultsKey) ?? defaults.data(forKey: Self.legacyKey),
           let savedRows = decodeSavedRows(data) {
            let unlisted = Set(defaults.stringArray(forKey: unlistedDefaultsKey) ?? [])
            rows = savedRows.filter { !unlisted.contains($0.id) }
            // A config saved before a built-in row existed has no entry for it.
            // Insert ahead of the library rows rather than appending: built-ins
            // lead on tvOS too, and a new row appended behind every library is
            // one the user has to go looking for. Requests goes straight after
            // Continue Watching, where Home drew it before it was a row (#861).
            for type in HomeRowType.allCases where !savedRows.contains(where: {
                if case .builtIn(let saved) = $0.type { return saved == type }
                return false
            }) {
                let config = HomeRowConfig(type: .builtIn(type), isEnabled: true)
                if type == .requests, let continueWatching = rows.firstIndex(where: { $0.type == .builtIn(.continueWatching) }) {
                    rows.insert(config, at: continueWatching + 1)
                } else if let firstLibrary = rows.firstIndex(where: { if case .library = $0.type { return true }; return false }) {
                    rows.insert(config, at: firstLibrary)
                } else {
                    rows.append(config)
                }
            }
        } else {
            // Default order: the built-ins, libraries added dynamically after
            // SashimiTV, then Requests, so the side menu reads Search,
            // Watchlist, SashimiTV, libraries, Lists, Requests, Dashboard,
            // Downloads (A1 parity).
            rows = Self.defaultRows
        }
    }

    static let defaultRows: [HomeRowConfig] = [HomeRowType.continueWatching, .channels, .requests].map {
        HomeRowConfig(type: .builtIn($0), isEnabled: true)
    }

    /// Where `updateLibraries` puts a library it has not seen: after the last
    /// library row, else after SashimiTV, else at the end.
    static func newLibraryIndex(in rows: [HomeRowConfig]) -> Int {
        if let last = rows.lastIndex(where: { if case .library = $0.type { return true }; return false }) {
            return last + 1
        }
        if let channels = rows.firstIndex(where: { $0.type == .builtIn(.channels) }) {
            return channels + 1
        }
        return rows.count
    }

    /// Falling back to defaults is correct, but doing it silently made a
    /// schema change indistinguishable from "user never customised".
    private func decodeSavedRows(_ data: Data) -> [HomeRowConfig]? {
        do {
            return try JSONDecoder().decode([HomeRowConfig].self, from: data)
        } catch {
            logger.error("Failed to decode home row config: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Saves `rows`, and the saved library rows they lack where they were.
    func saveRows() {
        let defaults = UserDefaults.standard
        do {
            let all = SettingsSync.writeOrder(local: rows, remote: savedRows(), id: \.id) { $0.isLibrary }
            defaults.set(try JSONEncoder().encode(all), forKey: userDefaultsKey)
            defaults.set(all.map(\.id).filter { id in !rows.contains { $0.id == id } }, forKey: unlistedDefaultsKey)
        } catch {
            // The user's row layout is dropped if this throws.
            logger.error("Failed to encode home row config: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func savedRows() -> [HomeRowConfig]? {
        UserDefaults.standard.data(forKey: userDefaultsKey).flatMap(decodeSavedRows)
    }

    func updateLibraries(_ libraries: [JellyfinLibrary]) {
        let before = rows
        // One listed again comes back where it was, as it was.
        rows = SettingsSync.writeOrder(local: rows, remote: savedRows(), id: \.id) { row in
            libraries.contains { $0.id == row.id }
        }

        // Add any new libraries that aren't in the list
        for library in libraries where !rows.contains(where: {
            if case .library(let id, _) = $0.type {
                return id == library.id
            }
            return false
        }) {
            rows.insert(HomeRowConfig(type: .library(id: library.id, name: library.name), isEnabled: true),
                        at: Self.newLibraryIndex(in: rows))
        }

        // Remove libraries that no longer exist
        rows.removeAll { config in
            if case .library(let id, _) = config.type {
                return !libraries.contains(where: { $0.id == id })
            }
            return false
        }

        if rows != before { saveRows() }
    }

    /// Follows the subscribed lists: a new one's row goes after Continue
    /// Watching, an unsubscribed one's row goes, and the rest stay where the
    /// user put them. Saves only when something changed.
    /// `keeping`: lists that haven't loaded; a row there is for one stays as
    /// it is.
    func updateWithLists(_ lists: [SharedList], titles: [String: String], keeping: Set<String> = []) {
        let kept = rows.map(\.id).filter { key in keeping.contains { HomeRowConfig.listRowKey($0) == key } }
        let keys = SharedLists.syncedRowKeys(
            current: rows.map(\.id),
            listKeys: lists.map { HomeRowConfig.listRowKey($0.id) } + kept,
            isListKey: { $0.hasPrefix("list_") },
            continueWatchingKey: HomeRowType.continueWatching.rawValue,
            heroKey: "hero"
        )
        let synced: [HomeRowConfig] = keys.compactMap { key in
            if let list = lists.first(where: { HomeRowConfig.listRowKey($0.id) == key }) {
                let existing = rows.first { $0.id == key }
                return HomeRowConfig(type: .list(id: list.id, title: titles[list.id] ?? list.name), isEnabled: existing?.isEnabled ?? true)
            }
            return rows.first { $0.id == key }
        }
        guard synced != rows else { return }
        rows = synced
        saveRows()
    }

    func toggleRow(at index: Int) {
        rows[index].isEnabled.toggle()
        saveRows()
    }

    /// Home & Side Menu's one list on iPad/Mac (#841): the rows, with Lists
    /// and the libraries Home has no row for among them.
    /// `available`: Requests and Dashboard while the account allows them (#845).
    func sideMenuEntries(libraryIds: [String], available: [RailOrder.Destination] = []) -> [SideMenuOrder.Entry] {
        SideMenuOrder.entries(rows: rows.map(\.sideMenuRow), libraryIds: libraryIds, saved: sideMenuOrder, available: available)
    }

    /// iPhone's Row Order: Home's rows, the Requests row only while
    /// `available` holds `.requests` (#861).
    func homeRowEntries(available: [RailOrder.Destination] = []) -> [SideMenuOrder.Entry] {
        SideMenuOrder.rowEntries(rows: rows.map(\.sideMenuRow), available: available)
    }

    /// Saves a drag in iPhone's Row Order. A row it does not list stays
    /// after the row it followed.
    func applyRowOrder(_ entries: [SideMenuOrder.Entry]) {
        let reordered = SideMenuOrder.reordered(rows, id: \.id, by: entries)
        guard reordered != rows else { return }
        rows = reordered
        saveRows()
    }

    /// Saves a drag in that list: the rows in their new order, as always, and
    /// where the menu-only entries sit among them.
    func applySideMenuOrder(_ entries: [SideMenuOrder.Entry]) {
        let keys = SideMenuOrder.savedKeys(entries)
        sideMenuOrder = keys
        UserDefaults.standard.set(keys, forKey: sideMenuOrderDefaultsKey)
        let reordered = SideMenuOrder.reordered(rows, id: \.id, by: entries)
        guard reordered != rows else { return }
        rows = reordered
        saveRows()
    }
}

extension HomeRowSettings {
    /// The rows turned off on Home, so their titles leave the hero too (#836).
    func heroHidden(itemLibraryIds: [String: String]) -> HeroRotation.Hidden {
        HeroRotation.Hidden(
            rows: rows.map { row in
                switch row.type {
                case .library(let id, _):
                    return .init(libraryId: id, isChannels: false, isVisible: row.isEnabled)
                case .builtIn(let type):
                    return .init(libraryId: nil, isChannels: type == .channels, isVisible: row.isEnabled)
                case .list:
                    return .init(libraryId: nil, isChannels: false, isVisible: row.isEnabled)
                }
            },
            itemLibraryIds: itemLibraryIds
        )
    }
}
