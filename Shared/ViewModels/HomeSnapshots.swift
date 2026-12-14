import Foundation

/// The last rows Home showed for each Plex server and account, in memory for
/// the app's life. Switching servers rebuilds Home (the root is keyed on the
/// session), so switching back to a Plex server used to show "Loading your
/// library…" until every request had answered (about 15 s on a real Apple
/// TV over the server's public address). With a snapshot, Home shows that
/// server's last rows at once and refreshes them behind.
///
/// Plex only: Jellyfin's Home behaves as it always has.
@MainActor
final class HomeSnapshots {
    static let shared = HomeSnapshots()

    struct Snapshot {
        let continueWatchingItems: [BaseItemDto]
        let continueWatchingLibraryNames: [String: String]
        let libraries: [JellyfinLibrary]
        let heroItems: [BaseItemDto]
        let heroItemLibraryNames: [String: String]
        let heroItemLibraryIds: [String: String]
    }

    private var snapshots: [String: Snapshot] = [:]

    /// The server-and-account key, or nil when there's none to scope by (or
    /// the server isn't Plex). Plex's key doesn't change with the connection
    /// the re-pick chooses.
    static func key(for client: any MediaLibraryClient) async -> String? {
        guard client.kind == .plex else { return nil }
        return await ContinueWatchingHideStore.scope(for: client)
    }

    func snapshot(for key: String) -> Snapshot? { snapshots[key] }

    /// Servers removed (or signed out) since they were last activated. A Home
    /// load that began before the removal can finish after it; its save is
    /// dropped rather than putting the server's rows back.
    private var forgotten: Set<String> = []

    func store(_ snapshot: Snapshot, for key: String) {
        guard !forgotten.contains(where: { key.hasPrefix(Self.prefix($0)) }) else { return }
        snapshots[key] = snapshot
    }

    /// A removed Plex server leaves no rows behind (keys are
    /// `ContinueWatchingHideStore.scope`'s `plex:<serverID>|<account>`).
    func forget(serverID: String) {
        forgotten.insert(serverID)
        snapshots = snapshots.filter { !$0.key.hasPrefix(Self.prefix(serverID)) }
    }

    /// The server is active again (added back, signed in again): its Home may
    /// keep rows once more.
    func remember(serverID: String) {
        forgotten.remove(serverID)
    }

    private static func prefix(_ serverID: String) -> String { "plex:\(serverID)|" }
}

extension HomeViewModel {
    /// A fresh Home (after a switch back to a Plex server) shows the server's
    /// last rows while it loads, instead of "Loading your library…".
    func showSnapshotIfEmpty(_ key: String?) {
        guard let key, continueWatchingItems.isEmpty, libraries.isEmpty, heroItems.isEmpty,
              let snapshot = HomeSnapshots.shared.snapshot(for: key) else { return }
        continueWatchingItems = snapshot.continueWatchingItems
        continueWatchingLibraryNames = snapshot.continueWatchingLibraryNames
        libraries = snapshot.libraries
        heroItems = snapshot.heroItems
        heroItemLibraryNames = snapshot.heroItemLibraryNames
        heroItemLibraryIds = snapshot.heroItemLibraryIds
    }

    /// After the Continue Watching row changes outside a full load (a removal,
    /// an undo, the row's reload), so a switch back never shows a removed or
    /// hidden card again.
    func refreshSnapshot(using client: any MediaLibraryClient) async {
        saveSnapshot(await HomeSnapshots.key(for: client))
    }

    /// Keeps what a successful load showed, for the next fresh Home.
    func saveSnapshot(_ key: String?) {
        guard let key else { return }
        HomeSnapshots.shared.store(HomeSnapshots.Snapshot(
            continueWatchingItems: continueWatchingItems,
            continueWatchingLibraryNames: continueWatchingLibraryNames,
            libraries: libraries,
            heroItems: heroItems,
            heroItemLibraryNames: heroItemLibraryNames,
            heroItemLibraryIds: heroItemLibraryIds
        ), for: key)
    }
}
