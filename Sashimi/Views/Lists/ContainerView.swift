import SwiftUI

/// The page an item opens: a list, what is inside a collection or folder, or
/// a title page (#1160).
struct TVItemPage: View {
    let item: BaseItemDto
    var forceYouTubeStyle = false
    var serverID: String?

    var body: some View {
        switch ContainerPage.page(for: item, serverID: serverID) {
        case .list(let list): ListDetailView(list: list)
        case .contents: ContainerView(item: item, serverID: serverID)
        case .title: MediaDetailView(item: item, forceYouTubeStyle: forceYouTubeStyle, serverID: serverID)
        }
    }
}

/// What is inside a collection or folder, in the list page's layout: the
/// focused title's Spotlight with Play, over the row of posters. A folder in
/// it opens the same page again.
struct ContainerView: View {
    let item: BaseItemDto
    /// The server the item came from, kept if another one becomes active.
    @State private var serverID: String?
    @StateObject private var grid: LibraryGridLoader
    @Environment(\.dismiss) private var dismiss

    @State private var selected: BaseItemDto?
    @State private var playing: BaseItemDto?
    /// The item the Spotlight shows: the last poster focused.
    @State private var spotlightId: String?

    init(item: BaseItemDto, serverID: String? = nil) {
        self.item = item
        let server = serverID ?? SessionManager.shared.activeServerId
        _serverID = State(initialValue: server)
        _grid = StateObject(wrappedValue: LibraryGridLoader(
            contentsOf: item.id, type: item.type,
            clientProvider: { SessionManager.shared.screenClient(forServerID: server) },
            showError: { ToastManager.shared.show($0) }
        ))
    }

    private var spotlightItem: BaseItemDto? {
        ContainerPage.spotlight(in: grid.items, pickedId: spotlightId)
    }

    var body: some View {
        ListSpotlightPage(
            eyebrow: ContainerPage.eyebrow(name: item.name, count: grid.knownCount),
            spotlight: spotlightItem.map(ListSpotlight.init(item:)),
            serverID: serverID,
            actions: {
                if let spotlightItem {
                    ListSpotlightActionButton(
                        action: ListSpotlight(item: spotlightItem).action,
                        onPlay: { playing = $0 }, onRequest: { _ in }, onSignIn: {}
                    )
                }
            },
            notice: {},
            posters: { content }
        )
        // A full-screen cover: the app root's toasts draw under it (#875).
        .toastOverlay()
        .fullScreenCover(item: $selected) { item in
            TVItemPage(item: item, serverID: serverID)
        }
        .fullScreenCover(item: $playing) { item in
            PlayerView(item: item, serverID: serverID, startFromBeginning: false)
        }
        .onChange(of: selected) { old, new in refresh(closed: old, opened: new) }
        .onChange(of: playing) { old, new in refresh(closed: old, opened: new) }
        .task { await grid.loadItems(.contents) }
        .onChange(of: grid.isGone) { _, gone in
            if gone {
                ToastManager.shared.show(ContainerPage.goneMessage, type: .info)
                dismiss()
            }
        }
    }

    private func notice(_ text: Text) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            text
                .font(Typography.body)
                .foregroundStyle(SashimiTheme.textTertiary)
            ActionButton(title: String(localized: "Retry"), icon: "arrow.clockwise", isPrimary: true) {
                Task { await grid.reload(.contents) }
            }
        }
    }

    /// What was open may be watched now, or deleted.
    private func refresh(closed: BaseItemDto?, opened: BaseItemDto?) {
        guard let closed, opened == nil else { return }
        Task { await grid.refreshItem(id: closed.id) }
    }

    @ViewBuilder
    private var content: some View {
        if grid.loadFailed {
            notice(Text("Failed to load"))
        } else if grid.isLoading {
            ProgressView()
                .focusable()
                .focusEffectDisabled()
        } else if grid.items.isEmpty {
            // Retry here too: a server still filling a new collection
            // answers with nothing.
            notice(Text("No items"))
        } else {
            ForEach(grid.items) { item in
                MediaPosterButton(
                    item: item, libraryName: item.libraryName, serverID: serverID,
                    onFocusChange: { focused in if focused { spotlightId = item.id } },
                    onSelect: { selected = item }
                )
                .onAppear {
                    guard grid.isNearEnd(item.id) else { return }
                    Task { await grid.loadMoreItems(.contents) }
                }
            }
        }
    }
}
