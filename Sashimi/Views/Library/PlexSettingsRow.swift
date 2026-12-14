import SwiftUI

/// Settings › Plex: the one Plex row, beside the server and account settings.
/// Signed in to Plex, it is the account row ("Signed in as …", Sign Out of
/// Plex) with the Watchlist's link beside it. Otherwise it runs the Watchlist's
/// own Connect Plex (the plex.tv/link code, or none with the shared account),
/// so it needs nothing from Requests, and hides without the Watchlist plugin.
/// Settings owns and loads `model`: while the row is hidden there is no view
/// to load from.
struct PlexSettingsRow: View {
    @ObservedObject var model: PlexSettingsModel
    @EnvironmentObject private var sessionManager: SessionManager
    @ObservedObject private var seerr = SeerrSession.shared
    @State private var connecting = false
    @State private var confirmDisconnect = false
    @State private var confirmSignOut = false
    @State private var choosing = false

    var body: some View {
        if model.row != .hidden {
            VStack(alignment: .leading, spacing: 10) {
                SettingsOptionRow(icon: "link", title: WatchlistText.plexRowTitle, subtitle: model.summary) {
                    select()
                }
                Text(model.footer)
                    .font(Typography.caption)
                    .foregroundStyle(SashimiTheme.textTertiary)
                    .padding(.horizontal, 28)
            }
            .fullScreenCover(isPresented: $connecting) {
                WatchlistPlexConnectView()
            }
            .resumingPlexConnect()
            .confirmationDialog(WatchlistText.plexRowTitle, isPresented: $choosing, titleVisibility: .visible) {
                ForEach(model.actions, id: \.self) { action in
                    if action == .disconnect {
                        Button(action.title, role: .destructive) { confirmDisconnect = true }
                    } else if action == .signOut {
                        Button(action.title, role: .destructive) { confirmSignOut = true }
                    } else {
                        Button(action.title) { connecting = true }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text([model.status, model.watchlistStatus].compactMap { $0 }.joined(separator: "\n"))
            }
            .destructiveConfirmation(
                WatchlistText.disconnectQuestion,
                isPresented: $confirmDisconnect,
                message: WatchlistText.disconnectMessage,
                confirmTitle: WatchlistText.disconnect
            ) {
                Task {
                    if !(await model.disconnect()) { ToastManager.shared.show(WatchlistText.couldntDisconnect) }
                }
            }
            .destructiveConfirmation(
                PlexAccountText.signOutQuestion,
                isPresented: $confirmSignOut,
                message: signOutMessage,
                confirmTitle: PlexAccountText.signOut
            ) {
                Task {
                    if !(await model.signOutEverywhere(session: sessionManager, seerr: seerr)) {
                        ToastManager.shared.show(WatchlistText.couldntDisconnect)
                    }
                }
            }
        }
    }

    /// Exactly what signing out removes, one line each.
    private var signOutMessage: String {
        guard let impact = model.signOutImpact(servers: sessionManager.servers, seerr: seerr) else { return "" }
        let lines = PlexAccountText.impactLines(impact)
        return lines.isEmpty ? PlexAccountText.signOutOnlyHere : lines.joined(separator: "\n")
    }

    /// One thing to do runs it; Reconnect or Disconnect asks which.
    private func select() {
        guard model.actions.count == 1, let only = model.actions.first else {
            choosing = true
            return
        }
        switch only {
        case .disconnect: confirmDisconnect = true
        case .signOut: confirmSignOut = true
        case .connect, .reconnect: connecting = true
        }
    }
}
