import SwiftUI

extension View {
    /// "<name> is no longer shared with you." with Remove / Not now.
    func plexServerUnavailableAlert() -> some View {
        modifier(PlexServerUnavailableAlert())
    }
}

struct PlexServerUnavailableAlert: ViewModifier {
    /// The question waits until a re-auth sheet has finished going away.
    static func isShown(unavailable: ServerConfig?, reauthSheetIsUp: Bool) -> Bool {
        unavailable != nil && !reauthSheetIsUp
    }

    @EnvironmentObject private var sessionManager: SessionManager

    func body(content: Content) -> some View {
        content
            .alert(
                PlexPickerText.noLongerShared(sessionManager.plexServerUnavailable?.displayName ?? String(localized: "This server")),
                isPresented: Binding(
                    get: {
                        PlexServerUnavailableAlert.isShown(
                            unavailable: sessionManager.plexServerUnavailable, reauthSheetIsUp: sessionManager.reauthSheetIsUp)
                    },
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
