import SwiftUI
import os

private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "HomeScreenSettings")

enum HomeRowType: String, Codable, CaseIterable {
    case hero
    case continueWatching
    /// Seerr requests (#861). A saved order without it gets it right after
    /// Continue Watching (`withRequestsRow`), where Home drew it before it
    /// was a row. The raw value must never change once shipped.
    case requests
    // Added after release. updateWithLibraries() appends any built-in type the
    // saved config lacks, so existing users gain the row without a bespoke
    // migration, and the raw value must never change once shipped.
    case channels

    var displayName: String {
        switch self {
        case .hero: return String(localized: "Featured")
        case .continueWatching: return String(localized: "Continue Watching")
        case .requests: return String(localized: "Requests")
        case .channels: return "SashimiTV"
        }
    }
}

struct HomeRowConfig: Codable, Identifiable, Equatable {
    let id: String
    let type: HomeRowType?  // nil for library and list rows
    let libraryId: String?  // for library rows
    let libraryName: String?
    var isVisible: Bool
    /// A subscribed shared list's row. Optional so configs saved before lists
    /// existed still decode.
    var listId: String?
    var listTitle: String?

    var displayName: String {
        if let type = type {
            return type.displayName
        }
        if listId != nil { return listTitle ?? String(localized: "Shared list") }
        return libraryName ?? String(localized: "Unknown Library")
    }

    static func list(id: String, title: String, visible: Bool = true) -> HomeRowConfig {
        HomeRowConfig(id: listRowKey(id), type: nil, libraryId: nil, libraryName: nil, isVisible: visible, listId: id, listTitle: title)
    }

    static func listRowKey(_ listId: String) -> String { "list_\(listId)" }

    static func builtIn(_ type: HomeRowType, visible: Bool = true) -> HomeRowConfig {
        HomeRowConfig(id: type.rawValue, type: type, libraryId: nil, libraryName: nil, isVisible: visible)
    }

    static func library(id: String, name: String, visible: Bool = true) -> HomeRowConfig {
        HomeRowConfig(id: "library_\(id)", type: nil, libraryId: id, libraryName: name, isVisible: visible)
    }
}

@MainActor
final class HomeScreenSettings: ObservableObject {
    static let shared = HomeScreenSettings()

    @Published var rowConfigs: [HomeRowConfig] = []
    @Published var needsRefresh = false
    /// Where Lists and the menu-only libraries sit among the rows in the side
    /// menu (#841): `SideMenuOrder` keys, nil until the user moves anything.
    /// Kept apart from `rowConfigs` so Home never sees those entries.
    @Published private(set) var sideMenuOrder: [String]?

    static let rowsKey = "homeScreenRowOrder"
    static let sideMenuOrderKey = "sideMenuOrder"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadSettings()
    }

    func loadSettings() {
        sideMenuOrder = defaults.stringArray(forKey: Self.sideMenuOrderKey)
        // Falling back to defaults is correct, but doing it silently made a
        // schema change indistinguishable from "user never customised".
        guard let data = defaults.data(forKey: Self.rowsKey),
              let configs = decodeSavedConfigs(data) else { return }
        rowConfigs = Self.withRequestsRow(configs)
    }

    /// The saved rows and order were replaced (another account). With none
    /// saved the rows are unknown until Home has loaded the libraries, as on
    /// a new install.
    func reload() {
        rowConfigs = []
        loadSettings()
    }

    /// `configs` with the Requests row (#861), straight after Continue
    /// Watching if they were saved without it.
    static func withRequestsRow(_ configs: [HomeRowConfig]) -> [HomeRowConfig] {
        guard !configs.contains(where: { $0.type == .requests }) else { return configs }
        var result = configs
        let index = result.firstIndex { $0.type == .continueWatching }.map { $0 + 1 } ?? 0
        result.insert(.builtIn(.requests), at: index)
        return result
    }

    private func decodeSavedConfigs(_ data: Data) -> [HomeRowConfig]? {
        do {
            return try JSONDecoder().decode([HomeRowConfig].self, from: data)
        } catch {
            logger.error("Failed to decode home row config: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func saveSettings() {
        do {
            let saved = defaults.data(forKey: Self.rowsKey).flatMap(decodeSavedConfigs) ?? []
            let data = try JSONEncoder().encode(Self.keepingOtherLibraries(rowConfigs, saved: saved))
            defaults.set(data, forKey: Self.rowsKey)
        } catch {
            // The user's row layout is silently dropped if this throws.
            logger.error("Failed to encode home row config: \(error.localizedDescription, privacy: .public)")
        }
        needsRefresh = true
    }

    /// `rows` plus the saved library rows they lack, each after the saved
    /// row it followed.
    ///
    /// `rowConfigs` holds only the libraries the server lists now (or none,
    /// after a load that failed), and a layout from before each account had
    /// its own names every server's. Saving just those dropped the rest, so
    /// they came back shown and in the default order.
    static func keepingOtherLibraries(_ rows: [HomeRowConfig], saved: [HomeRowConfig]) -> [HomeRowConfig] {
        var result = rows
        for (index, row) in saved.enumerated()
        where row.libraryId != nil && !result.contains(where: { $0.id == row.id }) {
            let previous = saved[..<index].last { candidate in result.contains { $0.id == candidate.id } }
            let position = previous.flatMap { candidate in result.firstIndex { $0.id == candidate.id } }.map { $0 + 1 } ?? 0
            result.insert(row, at: position)
        }
        return result
    }

    func updateWithLibraries(_ libraries: [JellyfinLibrary]) {
        // The saved rows, for a library this session has not shown yet: it
        // keeps the visibility it was given on an earlier visit to its server.
        let saved = defaults.data(forKey: Self.rowsKey).flatMap(decodeSavedConfigs) ?? []
        var newConfigs: [HomeRowConfig] = []

        // Add built-in rows if not already present. Requests follows the
        // libraries: the side menu's default order is Search, Watchlist,
        // SashimiTV, libraries, Lists, Requests, Dashboard (A1 parity). Saved
        // orders keep theirs (the sort below).
        func builtIn(_ type: HomeRowType) -> HomeRowConfig {
            rowConfigs.first { $0.type == type } ?? .builtIn(type)
        }
        for type in HomeRowType.allCases where type != .requests {
            newConfigs.append(builtIn(type))
        }

        // Add library rows
        for library in libraries {
            if let existing = rowConfigs.first(where: { $0.libraryId == library.id })
                ?? saved.first(where: { $0.libraryId == library.id }) {
                // Update name in case it changed
                var updated = existing
                if updated.libraryName != library.name {
                    updated = .library(id: library.id, name: library.name, visible: existing.isVisible)
                }
                newConfigs.append(updated)
            } else {
                newConfigs.append(.library(id: library.id, name: library.name))
            }
        }

        newConfigs.append(builtIn(.requests))

        // Subscribed lists keep their rows; updateWithLists owns them.
        newConfigs += rowConfigs.filter { $0.listId != nil }

        // Remove library rows that no longer exist
        rowConfigs = newConfigs.filter { config in
            if config.libraryId != nil {
                return libraries.contains { $0.id == config.libraryId }
            }
            return true
        }

        // Preserve order from saved settings
        if let data = defaults.data(forKey: Self.rowsKey),
           let savedConfigs = decodeSavedConfigs(data) {
            let savedOrder = Self.withRequestsRow(savedConfigs).map { $0.id }
            // Stable: rows the saved order lacks (new libraries) keep the
            // order built above instead of whatever sort() leaves them in.
            rowConfigs = rowConfigs.enumerated().sorted { a, b in
                let indexA = savedOrder.firstIndex(of: a.element.id) ?? Int.max
                let indexB = savedOrder.firstIndex(of: b.element.id) ?? Int.max
                return indexA != indexB ? indexA < indexB : a.offset < b.offset
            }.map(\.element)
        }
    }

    /// Follows the subscribed lists: a new one's row goes after Continue
    /// Watching, an unsubscribed one's row goes, and the rest stay where the
    /// user put them. Saves only when something changed.
    /// `keeping`: lists that haven't loaded; a row there is for one stays as
    /// it is.
    func updateWithLists(_ lists: [SharedList], titles: [String: String], keeping: Set<String> = []) {
        let kept = rowConfigs.map(\.id).filter { key in keeping.contains { HomeRowConfig.listRowKey($0) == key } }
        let keys = SharedLists.syncedRowKeys(
            current: rowConfigs.map(\.id),
            listKeys: lists.map { HomeRowConfig.listRowKey($0.id) } + kept,
            isListKey: { $0.hasPrefix("list_") },
            continueWatchingKey: HomeRowType.continueWatching.rawValue,
            heroKey: HomeRowType.hero.rawValue
        )
        let synced: [HomeRowConfig] = keys.compactMap { key in
            if let list = lists.first(where: { HomeRowConfig.listRowKey($0.id) == key }) {
                let title = titles[list.id] ?? list.name
                let existing = rowConfigs.first { $0.id == key }
                return .list(id: list.id, title: title, visible: existing?.isVisible ?? true)
            }
            return rowConfigs.first { $0.id == key }
        }
        guard synced != rowConfigs else { return }
        rowConfigs = synced
        saveSettings()
    }

    func toggleVisibility(for config: HomeRowConfig) {
        if let index = rowConfigs.firstIndex(where: { $0.id == config.id }) {
            rowConfigs[index].isVisible.toggle()
            saveSettings()
        }
    }

    /// Settings' one list (#841): the rows, with Lists and the libraries Home
    /// has no row for among them.
    /// `available`: Requests and Dashboard while the account allows them (#845).
    func sideMenuEntries(libraryIds: [String], available: [RailOrder.Destination] = []) -> [SideMenuOrder.Entry] {
        SideMenuOrder.entries(rows: rowConfigs.map(\.sideMenuRow), libraryIds: libraryIds, saved: sideMenuOrder, available: available)
    }

    /// Saves a new order from Settings: the rows in their new order, as
    /// always, and where the menu-only entries sit among them. Home reloads
    /// only when its own rows moved.
    func applySideMenuOrder(_ entries: [SideMenuOrder.Entry]) {
        let keys = SideMenuOrder.savedKeys(entries)
        sideMenuOrder = keys
        defaults.set(keys, forKey: Self.sideMenuOrderKey)
        let reordered = SideMenuOrder.reordered(rowConfigs, id: \.id, by: entries)
        guard reordered != rowConfigs else { return }
        rowConfigs = reordered
        saveSettings()
    }
}
