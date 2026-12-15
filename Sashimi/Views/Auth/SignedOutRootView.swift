import SwiftUI

/// What the app shows while signed out: a saved server that needs signing in
/// again gets its own sign-in (Jellyfin's prefilled form, or Sign in with
/// Plex — never the Jellyfin form for a Plex server); otherwise the choice of
/// Jellyfin or Plex.
struct SignedOutRootView: View {
    @EnvironmentObject private var sessionManager: SessionManager

    var body: some View {
        root
            // A Plex server re-auth found no longer shared asks here too.
            .plexServerUnavailableAlert()
    }

    @ViewBuilder
    private var root: some View {
        if let reauth = sessionManager.reauthServer, reauth.kind == .jellyfin {
            ServerConnectionView(
                prefillServerURL: reauth.url,
                prefillUsername: reauth.username
            )
            .id(reauth.id)
        } else if let reauth = sessionManager.reauthServer {
            PlexSignInFlowView(
                reauthServer: reauth,
                onCancel: { sessionManager.reauthServer = nil },
                onDone: {}
            )
            .id(reauth.id)
        } else {
            // An expired Jellyfin session opens on its form, as before.
            SignInChoiceView(initialRoute: sessionManager.logoutReason == .sessionExpired ? .jellyfin : nil)
        }
    }
}

extension View {
    /// The signed-in app's server prompts: re-auth for a saved server whose
    /// session expired (picking it in the switcher raises `reauthServer`),
    /// and "no longer shared" for a Plex server plex.tv stopped listing.
    func serverPrompts() -> some View {
        modifier(ServerPrompts()).plexServerUnavailableAlert()
    }

    /// "<name> is no longer shared with you." with Remove / Not now.
    func plexServerUnavailableAlert() -> some View {
        modifier(PlexServerUnavailableAlert())
    }
}

private struct ServerPrompts: ViewModifier {
    @EnvironmentObject private var sessionManager: SessionManager

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $sessionManager.reauthServer) { server in
                if server.kind == .plex {
                    PlexSignInFlowView(
                        reauthServer: server,
                        onCancel: { sessionManager.reauthServer = nil },
                        onDone: { sessionManager.reauthServer = nil }
                    )
                } else {
                    ServerConnectionView(
                        onCancel: { sessionManager.reauthServer = nil },
                        onComplete: { sessionManager.reauthServer = nil },
                        prefillServerURL: server.url,
                        prefillUsername: server.username
                    )
                    .onDisappear {
                        Task { await sessionManager.restoreActiveClient() }
                    }
                }
            }
    }
}

private struct PlexServerUnavailableAlert: ViewModifier {
    @EnvironmentObject private var sessionManager: SessionManager

    func body(content: Content) -> some View {
        content
            .alert(
                PlexPickerText.noLongerShared(sessionManager.plexServerUnavailable?.displayName ?? String(localized: "This server")),
                isPresented: Binding(
                    get: { sessionManager.plexServerUnavailable != nil },
                    set: { if !$0 { sessionManager.dismissPlexServerUnavailable() } }
                )
            ) {
                Button("Remove", role: .destructive) {
                    if let server = sessionManager.plexServerUnavailable {
                        Task { await sessionManager.removeServer(id: server.id) }
                    }
                    sessionManager.dismissPlexServerUnavailable()
                }
                Button("Not now", role: .cancel) { sessionManager.dismissPlexServerUnavailable() }
            }
    }
}
