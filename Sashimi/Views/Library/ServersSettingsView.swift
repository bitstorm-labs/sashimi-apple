import SwiftUI

struct ServersSettingsView: View {
    @EnvironmentObject private var sessionManager: SessionManager
    @State private var showAddServer = false
    @State private var choosingServerKind = false
    @State private var showAddPlexServer = false
    @State private var serverBeingEdited: ServerConfig?
    @State private var serverPendingRemoval: ServerConfig?

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Text("Servers")
                    .font(.largeTitle.bold())
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text("Select a server to switch, or edit its details. Hold to remove.")
                    .font(.callout)
                    .foregroundStyle(SashimiTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                ForEach(sessionManager.servers) { server in
                    ServerListRow(
                        server: server,
                        name: Self.rowName(of: server, among: sessionManager.servers),
                        isActive: server.id == sessionManager.activeServerId,
                        showsDefaultBadge: sessionManager.shouldShowDefaultServerBadge
                            && sessionManager.isDefaultServer(server.id),
                        onSwitch: { Task { await sessionManager.switchServer(to: server.id) } },
                        // Plex servers come from the Plex account: nothing to edit.
                        onEdit: ServerListRow.canEdit(server) ? { serverBeingEdited = server } : nil
                    )
                    .contextMenu {
                        // A Plex server has no edit form to offer it (#958).
                        if sessionManager.shouldOfferSetAsDefaultInList(for: server) {
                            Button {
                                sessionManager.setDefaultServer(to: server.id)
                            } label: {
                                Label("Set as Default", systemImage: "checkmark.circle")
                            }
                        }
                        Button(role: .destructive) {
                            serverPendingRemoval = server
                        } label: {
                            Label("Remove Server", systemImage: "trash")
                        }
                    }
                }

                Button {
                    choosingServerKind = true
                } label: {
                    HStack {
                        Image(systemName: "plus.circle.fill")
                        Text("Add Server")
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                }
            }
            .frame(maxWidth: 900)
            .padding(60)
        }
        .confirmationDialog("Add Server", isPresented: $choosingServerKind, titleVisibility: .visible) {
            Button(ServerKindText.jellyfinServer) { showAddServer = true }
            Button(ServerKindText.plexServer) { showAddPlexServer = true }
            Button("Cancel", role: .cancel) {}
        }
        .fullScreenCover(isPresented: $showAddServer) {
            AddServerSheet()
        }
        .fullScreenCover(isPresented: $showAddPlexServer) {
            PlexSignInFlowView(onCancel: { showAddPlexServer = false }, onDone: { showAddPlexServer = false })
                .environmentObject(sessionManager)
        }
        .fullScreenCover(item: $serverBeingEdited) { server in
            ServerEditView(server: server)
                .environmentObject(sessionManager)
        }
        .alert(
            NamedSentence.remove(server: nameToRemove),
            isPresented: Binding(
                get: { serverPendingRemoval != nil },
                set: { if !$0 { serverPendingRemoval = nil } }
            )
        ) {
            Button("Remove", role: .destructive) {
                if let server = serverPendingRemoval {
                    Task { await sessionManager.removeServer(id: server.id) }
                }
                serverPendingRemoval = nil
            }
            Button("Cancel", role: .cancel) { serverPendingRemoval = nil }
        } message: {
            Text("This signs out of the server on this device.")
        }
    }

    private var nameToRemove: String? {
        serverPendingRemoval.map { ServerSwitcherText.name(of: $0, among: sessionManager.servers) }
    }

    /// A Jellyfin row's second line already names the user.
    static func rowName(of server: ServerConfig, among saved: [ServerConfig]) -> String {
        server.kind == .plex ? ServerSwitcherText.name(of: server, among: saved) : server.displayName
    }
}

/// One saved server in Settings > Servers: switch on select, pencil to edit.
/// Uses the shared settings focus treatment (accent fill + ring, white text)
/// instead of the system platter, which drew the white title on white (#792).
struct ServerListRow: View {
    let server: ServerConfig
    let name: String
    let isActive: Bool
    let showsDefaultBadge: Bool
    let onSwitch: () -> Void
    /// Nil hides the pencil (Plex servers).
    let onEdit: (() -> Void)?
    @FocusState private var focusedButton: FocusedButton?

    enum FocusedButton { case server, edit }

    /// Only Jellyfin servers have an edit form; a Plex server's address and
    /// account come from plex.tv.
    static func canEdit(_ server: ServerConfig) -> Bool { server.isEditable }

    /// The line under the name: user and address for Jellyfin, as before;
    /// "Plex" (and who shares it) for Plex, never its address.
    static func subtitle(for server: ServerConfig) -> String {
        guard server.kind == .plex else { return "\(server.username) • \(server.displayAddress)" }
        if server.plex?.isOwned == false, let owner = server.plex?.sourceTitle, !owner.isEmpty {
            return String(localized: "Plex · Shared by \(owner)")
        }
        return String(localized: "Plex")
    }

    var body: some View {
        HStack(spacing: 18) {
            Button(action: onSwitch) {
                HStack {
                    Image(systemName: "server.rack")
                        .foregroundStyle(focusedButton == .server ? .white : SashimiTheme.accent)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .center, spacing: 8) {
                            Text(name)
                                .foregroundStyle(SashimiTheme.textPrimary)
                            if showsDefaultBadge {
                                DefaultServerBadge(tint: SashimiTheme.accent)
                            }
                        }
                        Text(Self.subtitle(for: server))
                            .font(.caption)
                            .foregroundStyle(focusedButton == .server ? .white.opacity(0.8) : SashimiTheme.textTertiary)
                    }
                    Spacer()
                    if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(focusedButton == .server ? .white : SashimiTheme.accent)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusHighlight(focusedButton == .server, cornerRadius: 12)
            }
            .buttonStyle(PlainNoHighlightButtonStyle())
            .focused($focusedButton, equals: .server)

            if let onEdit {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.title3)
                        .foregroundStyle(focusedButton == .edit ? .white : SashimiTheme.textSecondary)
                        .frame(width: 64, height: 64)
                        .contentShape(Rectangle())
                        .focusHighlight(focusedButton == .edit, cornerRadius: 12)
                }
                .buttonStyle(PlainNoHighlightButtonStyle())
                .focused($focusedButton, equals: .edit)
                .accessibilityLabel("Edit \(name)")
                .padding(.trailing, 8)
            }
        }
        // A filled shape, not a clip: clipping cut off the focused pencil and ring.
        .background(RoundedRectangle(cornerRadius: 12).fill(SashimiTheme.cardBackground))
    }
}

/// ServerConnectionView presented modally for adding an additional server.
/// Dismisses itself when the server list grows (login adds + activates).
struct AddServerSheet: View {
    @EnvironmentObject private var sessionManager: SessionManager
    @Environment(\.dismiss) private var dismiss
    @State private var initialCount = 0

    var body: some View {
        ServerConnectionView(onCancel: { dismiss() })
            .onAppear { initialCount = sessionManager.servers.count }
            .onChange(of: sessionManager.servers.count) { _, newCount in
                if newCount > initialCount { dismiss() }
            }
            .onExitCommand { dismiss() }
    }
}
