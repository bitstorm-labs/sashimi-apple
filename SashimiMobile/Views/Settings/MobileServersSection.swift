import SwiftUI

/// Settings › Servers: switch on tap, pencil to edit (Jellyfin only), swipe to
/// remove, long-press for Set as Default on a server with no edit form (Plex).
/// The Plex account's servers that aren't saved yet follow under "Shared with
/// you on Plex"; tapping one adds it and switches to it (#958).
struct MobileServersSection: View {
    @Binding var showAddServer: Bool
    @Binding var serverBeingEdited: ServerConfig?
    @ObservedObject private var sessionManager = SessionManager.shared
    @ObservedObject private var switcher = ServerSwitcherModel.shared

    var body: some View {
        Section("Servers") {
            ForEach(sessionManager.servers) { server in
                row(for: server)
            }
            .onDelete { offsets in
                let ids = offsets.map { sessionManager.servers[$0].id }
                Task { for id in ids { await sessionManager.removeServer(id: id) } }
            }

            Button {
                showAddServer = true
            } label: {
                Label("Add Server", systemImage: "plus.circle.fill")
            }
        }
        .onAppear { Task { await switcher.refresh() } }
        .serverSwitcherFailureAlert(switcher)

        let shared = switcher.sharedPlexChoices
        if !shared.isEmpty {
            Section(ServerSwitcherText.sharedOnPlex) {
                ForEach(shared) { choice in
                    Button(ServerSwitcherText.label(for: choice)) {
                        Task { await switcher.add(choice) }
                    }
                    .disabled(switcher.isAdding)
                }
            }
        }
    }

    private func row(for server: ServerConfig) -> some View {
        HStack {
            Button {
                Task { await sessionManager.switchServer(to: server.id) }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .center, spacing: 6) {
                        Text(ServerSwitcherText.label(for: server))
                            .foregroundStyle(.primary)
                        if sessionManager.shouldShowDefaultServerBadge,
                           sessionManager.isDefaultServer(server.id) {
                            DefaultServerBadge(tint: MobileColors.accent)
                        }
                    }
                    Text(ServerSwitcherText.detail(for: server))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            // A Plex server's address and account come from plex.tv: its
            // edit form would only refuse to save.
            if server.isEditable {
                Button {
                    serverBeingEdited = server
                } label: {
                    Image(systemName: "pencil")
                        .foregroundStyle(.tint)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Edit \(server.displayName)")
            }

            if server.id == sessionManager.activeServerId {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.tint)
            }
        }
        .contextMenu {
            if sessionManager.shouldOfferSetAsDefaultInList(for: server) {
                Button {
                    sessionManager.setDefaultServer(to: server.id)
                } label: {
                    Label("Set as Default", systemImage: "checkmark.circle")
                }
            }
        }
    }
}
