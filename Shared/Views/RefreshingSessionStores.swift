import SwiftUI

/// Loads the session-scoped Sashimi Lists stores for each signed-in session.
private struct RefreshingSessionStores: ViewModifier {
    let session: String
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            // Whether the server has a Watchlist, which decides its side-menu
            // entry (#894), before anything opens Lists.
            .task(id: session) { await WatchlistStore.shared.refresh() }
            // This user's Wrapped year, again on each return to the app, so a
            // window that opened while the app sat open shows without a relaunch.
            .task(id: session) { await WrappedStore.shared.refresh() }
            .onChange(of: scenePhase) { _, newPhase in
                guard newPhase == .active else { return }
                Task { await WrappedStore.shared.refresh() }
            }
    }
}

extension View {
    func refreshingSessionStores(session: String) -> some View {
        modifier(RefreshingSessionStores(session: session))
    }
}
