import SwiftUI

extension View {
    /// "<name> is no longer shared with you." with Remove / Not now, and
    /// "“<name>” was added as a separate server…" with OK.
    func plexServerUnavailableAlert() -> some View {
        modifier(PlexServerUnavailableAlert(reauthSheetIsUp: false))
    }

    /// The signed-in app's server prompts: `signIn` over the app for a saved
    /// server whose session expired (picking it in the switcher raises
    /// `reauthServer`), and "no longer shared" once that has gone away.
    /// `isCovering` is true from the sign-in until the last alert after it.
    func reauthPrompts<SignIn: View>(
        isCovering: Binding<Bool> = .constant(false), @ViewBuilder signIn: @escaping (ServerConfig) -> SignIn
    ) -> some View {
        modifier(ReauthPrompts(isCovering: isCovering, signIn: signIn))
    }
}

private struct ReauthPrompts<SignIn: View>: ViewModifier {
    @Binding var isCovering: Bool
    let signIn: (ServerConfig) -> SignIn

    @EnvironmentObject private var sessionManager: SessionManager
    /// The sign-in is on screen, from its content appearing until its
    /// dismissal has finished. The alert waits for it: asked for while the
    /// sheet was still animating away, UIKit refused the alert and it never
    /// showed (#987). Held here, by the presenter, and not by the session:
    /// one flag for every presenter was cleared by whichever sheet went
    /// first, and stayed set when a sign-out took the presenter away.
    @State private var sheetIsUp = false

    func body(content: Content) -> some View {
        presenting(content)
            .modifier(PlexServerUnavailableAlert(reauthSheetIsUp: sheetIsUp))
            .onChange(of: covers, initial: true) { _, covers in isCovering = covers }
    }

    private var covers: Bool {
        sheetIsUp || sessionManager.reauthServer != nil
            || sessionManager.plexServerUnavailable != nil || sessionManager.plexServerAddedSeparately != nil
    }

    private func presenting(_ content: Content) -> some View {
        #if os(tvOS)
        content.fullScreenCover(item: $sessionManager.reauthServer, onDismiss: { sheetIsUp = false }, content: signInSheet)
        #else
        content.sheet(item: $sessionManager.reauthServer, onDismiss: { sheetIsUp = false }, content: signInSheet)
        #endif
    }

    private func signInSheet(for server: ServerConfig) -> some View {
        signIn(server).onAppear { sheetIsUp = true }
    }
}

struct PlexServerUnavailableAlert: ViewModifier {
    /// The question waits until a re-auth sheet has finished going away.
    static func isShown(unavailable: ServerConfig?, reauthSheetIsUp: Bool) -> Bool {
        unavailable != nil && !reauthSheetIsUp
    }

    let reauthSheetIsUp: Bool
    @EnvironmentObject private var sessionManager: SessionManager

    private var unavailableName: String? {
        sessionManager.plexServerUnavailable.map { ServerSwitcherText.name(of: $0, among: sessionManager.servers) }
    }

    func body(content: Content) -> some View {
        content
            .alert(
                NamedSentence.noLongerShared(server: unavailableName),
                isPresented: Binding(
                    get: {
                        PlexServerUnavailableAlert.isShown(
                            unavailable: sessionManager.plexServerUnavailable, reauthSheetIsUp: reauthSheetIsUp)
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
            .alert(
                PlexPickerText.addedSeparately(sessionManager.plexServerAddedSeparately ?? ""),
                isPresented: Binding(
                    get: { sessionManager.plexServerAddedSeparately != nil && !reauthSheetIsUp },
                    set: { if !$0 { sessionManager.plexServerAddedSeparately = nil } }
                )
            ) {
                Button("OK", role: .cancel) { sessionManager.plexServerAddedSeparately = nil }
            }
    }
}
