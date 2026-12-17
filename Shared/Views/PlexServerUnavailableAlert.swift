import SwiftUI

extension View {
    /// "<name> is no longer shared with you." with Remove / Not now.
    func plexServerUnavailableAlert() -> some View {
        modifier(PlexServerUnavailableAlert())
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
