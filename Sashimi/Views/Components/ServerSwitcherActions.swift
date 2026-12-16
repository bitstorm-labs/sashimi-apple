import SwiftUI

/// The rows of the rail's Switch Server dialog (#958): each saved server as
/// "Server · account" (✓ on the active one), then the signed-in Plex
/// account's servers that aren't saved yet under "Shared with you on Plex".
/// Picking one of those adds it and switches to it.
struct ServerSwitcherActions: View {
    @EnvironmentObject private var sessionManager: SessionManager
    @ObservedObject var switcher: ServerSwitcherModel
    let onAddServer: () -> Void

    var body: some View {
        ForEach(sessionManager.servers) { server in
            let label = ServerSwitcherText.label(for: server)
            Button(server.id == sessionManager.activeServerId ? "✓ \(label)" : label) {
                Task { await sessionManager.switchServer(to: server.id) }
            }
        }
        let shared = switcher.sharedPlexChoices
        if !shared.isEmpty {
            // A dialog has no section headers: a disabled row stands in.
            Button("─ " + ServerSwitcherText.sharedOnPlex + " ─") {}
                .disabled(true)
            ForEach(shared) { choice in
                Button(ServerSwitcherText.label(for: choice)) {
                    Task { await switcher.add(choice) }
                }
            }
        }
        Button("Add Server…", action: onAddServer)
        Button("Cancel", role: .cancel) {}
    }
}
