import SwiftUI

/// Loads the session-scoped Sashimi Lists stores for each signed-in session.
private struct RefreshingSessionStores: ViewModifier {
    let session: String
    @Environment(\.scenePhase) private var scenePhase
    @State private var lastPhase: ScenePhase?

    func body(content: Content) -> some View {
        content
            // Whether the server has a Watchlist, which decides its side-menu
            // entry (#894), before anything opens Lists.
            .task(id: session) { await WatchlistStore.shared.refresh() }
            // This user's Wrapped year, again on a return from the background
            // (throttled by the store), so a window that opened while the app
            // sat open shows without a relaunch.
            .task(id: session) { await WrappedStore.shared.refresh() }
            .onChange(of: scenePhase, initial: true) { _, newPhase in
                defer { lastPhase = newPhase }
                // Not from .inactive: Control Centre or a sheet is not a return.
                guard newPhase == .active, lastPhase == .background else { return }
                // Unstructured on purpose: it outlives a session switch, and
                // the store's scope and generation guards drop its answer then.
                Task { await WrappedStore.shared.refreshOnReturn() }
            }
    }
}

extension View {
    func refreshingSessionStores(session: String) -> some View {
        modifier(RefreshingSessionStores(session: session))
    }
}
