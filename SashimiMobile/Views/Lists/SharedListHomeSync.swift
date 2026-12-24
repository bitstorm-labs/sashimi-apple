import SwiftUI

/// Keeps Home's list rows in step with the user's subscriptions: refreshes
/// them beside Home (never ahead of it) and gives each subscribed list a row
/// after Continue Watching. Waits for the first load of both the rows and the
/// subscriptions, so a slow start never drops a row the user placed.
private struct SharedListHomeSync: ViewModifier {
    @ObservedObject var rowSettings: HomeRowSettings
    @ObservedObject private var store = SharedListsStore.shared

    func body(content: Content) -> some View {
        content
            // On every appearance, the first included: a .task beside it
            // fetched the lists twice when Home first opened.
            .onAppear { Task { await refresh() } }
            .onChange(of: store.subscribedLists) { _, _ in sync() }
            .onChange(of: store.unloadedListIds) { _, _ in sync() }
            .onChange(of: store.hasLoaded) { _, _ in sync() }
            .onChange(of: rowSettings.rows.isEmpty) { _, _ in sync() }
    }

    /// Lists are the Sashimi Lists plugin's: a Plex server has none to load,
    /// and the last Jellyfin server's must not become rows of it.
    private var listsAllowed: Bool { SessionManager.shared.activeCapabilities.lists }

    private func refresh() async {
        guard listsAllowed else { return }
        await store.refresh()
    }

    private func sync() {
        guard listsAllowed, store.hasLoaded, !rowSettings.rows.isEmpty else { return }
        let lists = store.subscribedLists
        rowSettings.updateWithLists(lists, titles: Dictionary(lists.map {
            ($0.id, store.rowTitle(of: $0))
        }, uniquingKeysWith: { first, _ in first }), keeping: store.unloadedListIds)
    }
}

extension View {
    func sharedListHomeSync(_ rowSettings: HomeRowSettings) -> some View {
        modifier(SharedListHomeSync(rowSettings: rowSettings))
    }
}
