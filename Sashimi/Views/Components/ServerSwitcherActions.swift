import SwiftUI

/// The rows of the rail's Switch Server dialog (#958): each saved server as
/// "Server · account" (✓ on the active one), with its address where two would
/// read the same (#1177), then the signed-in Plex
/// account's servers that aren't saved yet under "More Plex servers".
/// Picking one of those adds it and switches to it.
struct ServerSwitcherActions: View {
    @EnvironmentObject private var sessionManager: SessionManager
    @ObservedObject var switcher: ServerSwitcherModel
    let onAddServer: () -> Void

    var body: some View {
        ForEach(ServerSwitcherText.entries(for: sessionManager.servers)) { entry in
            // A dialog's button is one line: the whole address follows the
            // name, and the system cuts it in the middle or scrolls it when
            // focused.
            let label = entry.oneLine
            Button(entry.id == sessionManager.activeServerId ? "✓ \(label)" : label) {
                Task { await sessionManager.switchServer(to: entry.id) }
            }
        }
        let shared = switcher.sharedPlexChoices
        if !shared.isEmpty {
            // A dialog has no section headers: a disabled row stands in.
            Button("─ " + ServerSwitcherText.morePlexServers + " ─") {}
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
