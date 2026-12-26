import SwiftUI

/// What is inside a collection or folder, in the list page's layout: the
/// selected title's Spotlight with Play, over the poster grid (#1160). A tap
/// on a folder opens it at once; other titles go through the Spotlight, as on
/// a list.
struct MobileContainerView: View {
    let item: BaseItemDto
    /// The server the item came from, kept if another one becomes active.
    @State private var serverID: String?
    @StateObject private var grid: LibraryGridLoader
    @Environment(\.dismiss) private var dismiss

    @State private var opened: BaseItemDto?
    /// Opened last: its watched state may have changed, or it's deleted.
    @State private var openedId: String?
    @State private var playing: BaseItemDto?
    /// The item the Spotlight shows: the one last tapped.
    @State private var spotlightId: String?
    /// Taps that selected a title, so the page scrolls back up to it.
    @State private var selectionCount = 0

    private let columns = [GridItem(.adaptive(minimum: PhoneSizing.posterWidth, maximum: MobileSizing.posterWidth), spacing: MobileSpacing.sm, alignment: .top)]

    init(item: BaseItemDto, serverID: String? = nil) {
        self.item = item
        let server = serverID ?? SessionManager.shared.activeServerId
        _serverID = State(initialValue: server)
        _grid = StateObject(wrappedValue: LibraryGridLoader(
            contentsOf: item.id, type: item.type,
            clientProvider: { SessionManager.shared.screenClient(forServerID: server) }
        ))
    }

    private var spotlightItem: BaseItemDto? {
        ContainerPage.spotlight(in: grid.items, pickedId: spotlightId)
    }

    var body: some View {
        MobileListSpotlightPage(
            eyebrow: ContainerPage.eyebrow(name: item.name, count: grid.knownCount),
            spotlight: spotlightItem.map(ListSpotlight.init(item:)),
            selectionCount: selectionCount,
            serverID: serverID,
            actions: { actions },
            notice: {},
            content: { content }
        )
        .navigationDestination(item: $opened) { item in
            AdaptiveDetailView(item: item, libraryName: item.libraryName, serverID: serverID)
        }
        .fullScreenPlayer(item: $playing, serverID: serverID)
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // Runs again on the way back from an item: refresh that one.
            if let id = openedId {
                openedId = nil
                await grid.refreshItem(id: id)
            }
            await grid.loadItems(.contents)
        }
        .refreshable { await grid.refresh(.contents) }
        .onChange(of: opened) { _, item in
            if let item { openedId = item.id }
        }
        .onChange(of: playing) { old, new in
            guard let old, new == nil else { return }
            Task { await grid.refreshItem(id: old.id) }
        }
    }

    @ViewBuilder
    private var actions: some View {
        if let spotlightItem {
            MobileListSpotlightAction(action: ListSpotlight(item: spotlightItem).action) { playing = $0 }
            MobileListSpotlightDetailsButton(opensContents: opensContents(spotlightItem)) { opened = spotlightItem }
        }
    }

    @ViewBuilder
    private var content: some View {
        if grid.isGone {
            ContentUnavailableView {
                Label(ContainerPage.goneMessage, systemImage: "exclamationmark.triangle")
            } actions: {
                Button("Done") { dismiss() }
            }
        } else if grid.loadFailed {
            ContentUnavailableView {
                Label("Failed to load", systemImage: "exclamationmark.triangle")
            } description: {
                Text("Check your connection to the server.")
            } actions: {
                Button("Retry") { Task { await grid.reload(.contents) } }
            }
        } else if grid.isLoading {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 200)
        } else if grid.items.isEmpty {
            // Retry here too: a server still filling a new collection
            // answers with nothing.
            ContentUnavailableView {
                Label("No Items", systemImage: "rectangle.stack")
            } actions: {
                Button("Retry") { Task { await grid.reload(.contents) } }
            }
        } else {
            LazyVGrid(columns: columns, alignment: .leading, spacing: MobileSpacing.md) {
                ForEach(grid.items) { item in
                    poster(item)
                }
            }
            if grid.loadMoreFailed {
                HStack(spacing: MobileSpacing.sm) {
                    Label("Couldn't load every item.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(MobileColors.warning)
                    Button("Retry") { loadMore() }
                }
                .font(MobileTypography.caption)
            } else if grid.isLoadingMore {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
    }

    private func poster(_ item: BaseItemDto) -> some View {
        Button { tap(item) } label: {
            MobileRecentlyAddedCard(
                item: item, width: PhoneSizing.posterWidth, libraryName: item.libraryName,
                isCircular: false, isLandscape: false, badgeCount: nil, serverID: serverID
            )
            .listSpotlightSelected(item.id == spotlightItem?.id)
        }
        .buttonStyle(.plain)
        .listSpotlightSpoken(isShown: item.id == spotlightItem?.id, opensAtOnce: opensContents(item))
        .onAppear {
            // After a failure the notice's Retry asks again, not every card.
            guard !grid.loadMoreFailed, grid.isNearEnd(item.id) else { return }
            loadMore()
        }
    }

    private func opensContents(_ item: BaseItemDto) -> Bool { item.type?.opensItsContents == true }

    private func tap(_ item: BaseItemDto) {
        if opensContents(item) {
            opened = item
            return
        }
        switch ListSpotlightTap.tapped(item.id, shownId: spotlightItem?.id) {
        case .select(let id):
            spotlightId = id
            selectionCount += 1
        case .open:
            opened = item
        }
    }

    private func loadMore() {
        Task { await grid.loadMoreItems(.contents) }
    }
}
