import SwiftUI
import NukeUI

/// Watched/favorites filter (mirrors tvOS LibraryFilterOption).
enum MobileLibraryFilter: String, CaseIterable, Identifiable {
    case all
    case unwatched
    case watched
    case favorites

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return String(localized: "All")
        case .unwatched: return String(localized: "Unwatched")
        case .watched: return String(localized: "Watched")
        case .favorites: return String(localized: "Favorites")
        }
    }

    /// The filters a server can answer: Plex has no favorites.
    static func available(for capabilities: ServerCapabilities) -> [MobileLibraryFilter] {
        allCases.filter { $0 != .favorites || capabilities.favorites }
    }

    // swiftlint:disable discouraged_optional_boolean
    var isPlayed: Bool? {
        switch self {
        case .unwatched: return false
        case .watched: return true
        default: return nil
        }
    }

    var isFavorite: Bool? {
        self == .favorites ? true : nil
    }
    // swiftlint:enable discouraged_optional_boolean
}

struct MobileLibraryBrowseView: View {
    let libraryId: String
    let libraryName: String
    let collectionType: String?
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// The grid's pages, shared with tvOS (see `LibraryGridLoader`).
    @StateObject private var grid: LibraryGridLoader
    @State private var sort = LibrarySortChoice()
    /// The letter a finger went to last; a slower jump to another one gives way.
    @State private var letterJump: Task<Void, Never>?
    @State private var filter: MobileLibraryFilter = .all
    /// This library's layout (#497), remembered per library on this device.
    @State private var viewMode: LibraryViewMode = .poster
    @State private var searchText = ""
    /// The search the grid shows: `searchText` once typing pauses.
    @State private var appliedSearch = ""
    /// The title opened last: its watched state and favorite may have changed.
    @State private var openedItemId: String?
    /// Set by the Shuffle button to present the player on a random item.
    @State private var shuffleItem: BaseItemDto?

    private var isYouTubeLibrary: Bool {
        libraryName.lowercased().contains("youtube")
    }

    init(libraryId: String, libraryName: String, collectionType: String?) {
        self.libraryId = libraryId
        self.libraryName = libraryName
        self.collectionType = collectionType
        // Failures show in the page (Retry), not as a toast.
        _grid = StateObject(wrappedValue: LibraryGridLoader(
            libraryId: libraryId,
            collectionType: collectionType,
            pageSize: 100,
            showError: { _ in }
        ))
    }

    private var items: [BaseItemDto] { grid.items }

    /// What every page is asked for; the grid starts over when it changes.
    private var query: LibraryGridLoader.Query {
        LibraryGridLoader.Query(
            sortBy: sort.option.rawValue,
            sortOrder: sort.order.rawValue,
            isPlayed: filter.isPlayed,
            isFavorite: filter.isFavorite,
            searchTerm: appliedSearch.isEmpty ? nil : appliedSearch
        )
    }

    /// Shuffle: play one random item — a random movie for a movie library;
    /// for a TV library, what the TV Shuffle setting picks.
    private func shufflePlay() async {
        if let item = try? await TVShuffle.pick(
            libraryId: libraryId,
            itemTypes: TVShuffle.itemTypes(for: collectionType),
            mode: PlaybackSettings.shared.tvShuffleMode,
            source: SessionManager.shared.currentClient
        ) {
            DetailAmbience.stopForPlayback()
            shuffleItem = item
        }
    }

    // Covers fill their column: derive the column count from the available
    // width, then hand each card the exact column width. The old fixed-width
    // cards left big vertical gaps on smaller iPhones (2 columns ~163pt wide
    // but covers only 110pt).
    private func gridMetrics(availableWidth: CGFloat) -> (columns: [GridItem], cardWidth: CGFloat) {
        let spacing = MobileSpacing.md
        let avail = availableWidth - spacing * 2   // matches the grid's horizontal padding
        let target: CGFloat = viewMode == .thumbnails
            ? (sizeClass == .compact ? 170 : 260)
            : (sizeClass == .compact ? 118 : 165)
        let count = max(2, Int((avail + spacing) / (target + spacing)))
        let cardWidth = floor((avail - spacing * CGFloat(count - 1)) / CGFloat(count))
        let cols = Array(repeating: GridItem(.fixed(cardWidth), spacing: spacing), count: count)
        return (cols, cardWidth)
    }

    var body: some View {
        GeometryReader { geo in
        ScrollViewReader { proxy in
        ScrollView {
            if grid.isLoading && items.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 300)
            } else if grid.loadFailed {
                ContentUnavailableView {
                    Label("Couldn't Load This Library", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Check your connection to the server.")
                } actions: {
                    Button("Retry") { reload() }
                }
                .frame(maxWidth: .infinity, minHeight: 300)
            } else if items.isEmpty {
                emptyState
            } else {
                let metrics = gridMetrics(availableWidth: geo.size.width)
                VStack(alignment: .leading, spacing: MobileSpacing.sm) {
                    Text(countText)
                        .font(MobileTypography.captionSmall)
                        .foregroundStyle(MobileColors.textTertiary)
                        .padding(.horizontal, MobileSpacing.md)

                    if viewMode.isList {
                        LazyVStack(spacing: 0) {
                            ForEach(items, id: \.id) { item in
                                NavigationLink {
                                    detail(for: item)
                                } label: {
                                    LibraryItemRow(item: item, mode: viewMode,
                                                   titleColor: MobileColors.textPrimary,
                                                   detailColor: MobileColors.textSecondary)
                                        .padding(.vertical, viewMode == .list ? MobileSpacing.sm : MobileSpacing.md)
                                }
                                .buttonStyle(.plain)
                                .contextMenu { ItemContextMenu(item: item) }
                                .onAppear { itemAppeared(item) }
                                Divider().overlay(MobileColors.progressBackground)
                            }
                        }
                        .padding(.horizontal, MobileSpacing.md)
                    } else {
                        LazyVGrid(columns: metrics.columns, spacing: MobileSpacing.md) {
                            ForEach(items, id: \.id) { item in
                                NavigationLink {
                                    detail(for: item)
                                } label: {
                                    MobileRecentlyAddedCard(
                                        item: item,
                                        width: metrics.cardWidth,
                                        libraryName: libraryName,
                                        isCircular: viewMode == .poster && isYouTubeLibrary && item.type == .series,
                                        isLandscape: viewMode == .thumbnails,
                                        badgeCount: nil
                                    )
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    ItemContextMenu(item: item)
                                }
                                .onAppear { itemAppeared(item) }
                            }
                        }
                        .padding(.horizontal, MobileSpacing.md)
                    }

                    if grid.loadMoreFailed {
                        partialLoadNotice
                    } else if grid.isLoadingMore {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, MobileSpacing.md)
            }
        }
        // The letters are where the scroll bar would be.
        .scrollIndicators(showsLetters ? .hidden : .automatic)
        .overlay(alignment: .trailing) {
            if showsLetters {
                LetterIndex(letters: LibraryLetters.shown(sort.order)) { jump(to: $0, proxy) }
            }
        }
        .background(MobileColors.background)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic))
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !isYouTubeLibrary {
                    Button {
                        Task { await shufflePlay() }
                    } label: {
                        Image(systemName: "shuffle")
                    }
                    .accessibilityLabel("Shuffle")
                }
                viewMenu
                sortMenu
                filterMenu
            }
        }
        .fullScreenPlayer(item: $shuffleItem)
        .task {
            viewMode = LibraryViewModeStore.mode(for: libraryId)
            // Runs again on the way back from a title: refresh that one.
            if let id = openedItemId {
                openedItemId = nil
                await grid.refreshItem(id: id)
            }
            await grid.loadItems(query)
        }
        .onChange(of: query) { _, _ in reload() }
        .task(id: searchText) {
            let term = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            // Not a request per keystroke; clearing the field needs no wait.
            if !term.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            appliedSearch = term
        }
        .onReceive(NotificationCenter.default.publisher(for: .sashimiPlayedStateDidChange)) { note in
            guard let change = PlayedStateChange.from(note) else { return }
            Task { await grid.refreshItem(id: change.itemId) }
        }
        }
        }
    }

    private var showsLetters: Bool {
        !items.isEmpty && LibraryLetters.isOffered(sort, searchText: searchText, totalCount: grid.totalCount)
    }

    /// To the letter's first title, after loading the rest of the library when
    /// it is further down than what is loaded.
    private func jump(to letter: String, _ proxy: ScrollViewProxy) {
        letterJump?.cancel()
        let query = query
        letterJump = Task {
            let target = { LibraryLetters.target(for: letter, in: grid, order: sort.order) }
            if target() == nil {
                // Its own task: another letter must not stop the load.
                await Task { await grid.loadAllRemainingItems(query) }.value
            }
            guard !Task.isCancelled, query == self.query, let target = target() else { return }
            proxy.scrollTo(target.id, anchor: .top)
        }
    }

    private func detail(for item: BaseItemDto) -> some View {
        AdaptiveDetailView(item: item, libraryName: libraryName)
            .onAppear { openedItemId = item.id }
    }

    /// Everything the server has for this filter and search, loaded or not.
    private var countText: String {
        grid.totalCount == 1 ? String(localized: "1 item") : String(localized: "\(grid.totalCount) items")
    }

    /// The next page didn't arrive.
    private var partialLoadNotice: some View {
        HStack(spacing: MobileSpacing.sm) {
            Label("Couldn't load every item.", systemImage: "exclamationmark.triangle")
                .font(MobileTypography.caption)
                .foregroundStyle(MobileColors.warning)
            Button("Retry") { loadMore() }
                .font(MobileTypography.caption.weight(.semibold))
        }
        .padding(.horizontal, MobileSpacing.md)
    }

    @ViewBuilder
    private var emptyState: some View {
        if !appliedSearch.isEmpty {
            ContentUnavailableView.search(text: appliedSearch)
                .frame(maxWidth: .infinity, minHeight: 300)
        } else if filter != .all {
            ContentUnavailableView {
                Label("No Items", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("Nothing matches the \(filter.label) filter.")
            } actions: {
                Button("Clear Filter") { filter = .all }
            }
            .frame(maxWidth: .infinity, minHeight: 300)
        } else {
            ContentUnavailableView(
                "No Items",
                systemImage: "rectangle.stack",
                description: Text("This library is empty.")
            )
            .frame(maxWidth: .infinity, minHeight: 300)
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: $sort.option) {
                ForEach(LibrarySortOption.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            Divider()
            Button {
                sort.toggleOrder()
            } label: {
                Label(sort.order.displayName, systemImage: sort.order.icon)
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Sort")
    }

    private var viewMenu: some View {
        Menu {
            Picker("View", selection: Binding(
                get: { viewMode },
                set: { mode in
                    viewMode = mode
                    LibraryViewModeStore.set(mode, for: libraryId)
                }
            )) {
                ForEach(LibraryViewMode.allCases) { mode in
                    Label(mode.displayName, systemImage: mode.systemImage).tag(mode)
                }
            }
        } label: {
            Image(systemName: viewMode.systemImage)
        }
        .accessibilityLabel("View")
        .accessibilityValue(viewMode.displayName)
    }

    private var filterMenu: some View {
        Menu {
            Picker("Filter", selection: $filter) {
                ForEach(MobileLibraryFilter.available(for: SessionManager.shared.activeCapabilities)) { option in
                    Text(option.label).tag(option)
                }
            }
        } label: {
            Image(systemName: filter == .all
                ? "line.3.horizontal.decrease.circle"
                : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel("Filter")
        .accessibilityValue(filter == .all ? "" : filter.label)
    }

    /// The next page as the grid nears its end. After a failure the notice's
    /// Retry asks again, not every card that scrolls past.
    private func itemAppeared(_ item: BaseItemDto) {
        guard grid.hasMore, !grid.isLoadingMore, !grid.loadMoreFailed, grid.isNearEnd(item.id) else { return }
        loadMore()
    }

    private func loadMore() {
        Task { await grid.loadMoreItems(query) }
    }

    private func reload() {
        Task { await grid.reload(query) }
    }
}
