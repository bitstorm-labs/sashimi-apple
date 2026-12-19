import SwiftUI
import NukeUI

/// Sort fields for library browsing (mirrors tvOS LibrarySortOption).
private enum LibrarySort: String, CaseIterable, Identifiable {
    case name = "SortName"
    case dateAdded = "DateCreated"
    case releaseDate = "PremiereDate"
    case rating = "CommunityRating"
    case runtime = "Runtime"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .name: return String(localized: "Name")
        case .dateAdded: return String(localized: "Date Added")
        case .releaseDate: return String(localized: "Release Date")
        case .rating: return String(localized: "Rating")
        case .runtime: return String(localized: "Runtime")
        }
    }
}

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

    @State private var items: [BaseItemDto] = []
    @State private var isLoading = true
    @State private var totalCount = 0
    @State private var sort: LibrarySort = .name
    @State private var sortAscending = true
    @State private var filter: MobileLibraryFilter = .all
    /// This library's layout (#497), remembered per library on this device.
    @State private var viewMode: LibraryViewMode = .poster
    @State private var searchText = ""
    /// Invalidates the in-flight load loop when sort/filter changes mid-fetch.
    @State private var loadGeneration = 0
    /// The last load stopped on an error: nothing, or only part of the library, arrived.
    @State private var loadFailed = false
    /// Set by the Shuffle button to present the player on a random item.
    @State private var shuffleItem: BaseItemDto?

    private var isYouTubeLibrary: Bool {
        libraryName.lowercased().contains("youtube")
    }

    private var includeTypes: [ItemType]? {
        switch collectionType {
        case "movies": return [.movie]
        case "tvshows": return [.series]
        default: return nil
        }
    }

    /// Shuffle: play one random item — a random movie for a movie library;
    /// for a TV library, what the TV Shuffle setting picks.
    private func shufflePlay() async {
        let types: [ItemType] = collectionType == "tvshows" ? [.episode] : [.movie]
        if let item = try? await TVShuffle.pick(
            libraryId: libraryId,
            itemTypes: types,
            mode: PlaybackSettings.shared.tvShuffleMode,
            source: SessionManager.shared.currentClient
        ) {
            DetailAmbience.stopForPlayback()
            shuffleItem = item
        }
    }

    /// Search filters client-side — the whole library is loaded eagerly.
    private var displayedItems: [BaseItemDto] {
        guard !searchText.isEmpty else { return items }
        return items.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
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
        ScrollView {
            if isLoading && items.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 300)
            } else if loadFailed && items.isEmpty {
                ContentUnavailableView {
                    Label("Couldn't Load This Library", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Check your connection to the server.")
                } actions: {
                    Button("Retry") { reload() }
                }
                .frame(maxWidth: .infinity, minHeight: 300)
            } else if displayedItems.isEmpty {
                emptyState
            } else {
                let metrics = gridMetrics(availableWidth: geo.size.width)
                VStack(alignment: .leading, spacing: MobileSpacing.sm) {
                    Text(countText)
                        .font(MobileTypography.captionSmall)
                        .foregroundStyle(MobileColors.textTertiary)
                        .padding(.horizontal, MobileSpacing.md)

                    if loadFailed {
                        partialLoadNotice
                    }

                    if viewMode.isList {
                        LazyVStack(spacing: 0) {
                            ForEach(displayedItems, id: \.id) { item in
                                NavigationLink {
                                    AdaptiveDetailView(item: item, libraryName: libraryName)
                                } label: {
                                    LibraryItemRow(item: item, mode: viewMode,
                                                   titleColor: MobileColors.textPrimary,
                                                   detailColor: MobileColors.textSecondary)
                                        .padding(.vertical, viewMode == .list ? MobileSpacing.sm : MobileSpacing.md)
                                }
                                .buttonStyle(.plain)
                                .contextMenu { ItemContextMenu(item: item) }
                                Divider().overlay(MobileColors.progressBackground)
                            }
                        }
                        .padding(.horizontal, MobileSpacing.md)
                    } else {
                        LazyVGrid(columns: metrics.columns, spacing: MobileSpacing.md) {
                            ForEach(displayedItems, id: \.id) { item in
                                NavigationLink {
                                    AdaptiveDetailView(item: item, libraryName: libraryName)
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
                            }
                        }
                        .padding(.horizontal, MobileSpacing.md)
                    }
                }
                .padding(.vertical, MobileSpacing.md)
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
            await loadItems()
        }
        .onChange(of: sort) { _, _ in reload() }
        .onChange(of: sortAscending) { _, _ in reload() }
        .onChange(of: filter) { _, _ in reload() }
        }
    }

    private var countText: String {
        if !searchText.isEmpty {
            return String(localized: "\(displayedItems.count) of \(totalCount) items")
        }
        return totalCount == 1 ? String(localized: "1 item") : String(localized: "\(totalCount) items")
    }

    /// Only part of the library arrived: the count above is the full one.
    private var partialLoadNotice: some View {
        HStack(spacing: MobileSpacing.sm) {
            Label("Couldn't load every item.", systemImage: "exclamationmark.triangle")
                .font(MobileTypography.caption)
                .foregroundStyle(MobileColors.warning)
            Button("Retry") { reload() }
                .font(MobileTypography.caption.weight(.semibold))
        }
        .padding(.horizontal, MobileSpacing.md)
    }

    @ViewBuilder
    private var emptyState: some View {
        if !searchText.isEmpty {
            ContentUnavailableView.search(text: searchText)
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
            Picker("Sort By", selection: $sort) {
                ForEach(LibrarySort.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            Divider()
            Button {
                sortAscending.toggle()
            } label: {
                Label(
                    sortAscending ? "Ascending" : "Descending",
                    systemImage: sortAscending ? "arrow.up" : "arrow.down"
                )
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

    private func reload() {
        loadGeneration += 1
        items = []
        totalCount = 0
        loadFailed = false
        isLoading = true
        Task { await loadItems() }
    }

    private func loadItems() async {
        let generation = loadGeneration
        let client = SessionManager.shared.currentClient
        let sortBy = sort.rawValue
        let sortOrder = sortAscending ? "Ascending" : "Descending"
        let filter = filter
        let includeTypes = includeTypes
        let outcome = await LibraryPageLoader.loadAll(
            fetch: { startIndex in
                try await client.getItems(
                    parentId: libraryId,
                    includeTypes: includeTypes,
                    sortBy: sortBy,
                    sortOrder: sortOrder,
                    limit: LibraryPageLoader.pageSize,
                    startIndex: startIndex,
                    isPlayed: filter.isPlayed,
                    isFavorite: filter.isFavorite
                )
            },
            isCurrent: { generation == loadGeneration },
            onPage: { loaded, total in
                items = loaded
                totalCount = total
            }
        )
        if generation == loadGeneration {
            loadFailed = outcome == .failed
            isLoading = false
        }
    }
}

/// Fetches a whole library a page at a time for the browse view, handing
/// over what has arrived after every page so the grid fills in as it loads.
@MainActor
enum LibraryPageLoader {
    enum Outcome: Equatable {
        case finished
        case failed
        /// A newer load (another sort or filter) took over.
        case superseded
    }

    static let pageSize = 100

    static func loadAll(
        fetch: (_ startIndex: Int) async throws -> ItemsResponse,
        isCurrent: () -> Bool,
        onPage: (_ loaded: [BaseItemDto], _ totalCount: Int) -> Void
    ) async -> Outcome {
        do {
            let first = try await fetch(0)
            guard isCurrent() else { return .superseded }
            var loaded = first.items
            onPage(loaded, first.totalRecordCount)
            while loaded.count < first.totalRecordCount {
                let more = try await fetch(loaded.count)
                guard isCurrent() else { return .superseded }
                guard !more.items.isEmpty else { break }
                loaded.append(contentsOf: more.items)
                onPage(loaded, first.totalRecordCount)
            }
        } catch {
            // Keep what arrived, but say the rest didn't: a swallowed error
            // read as "This library is empty." or a short list under the
            // full count.
            return isCurrent() ? .failed : .superseded
        }
        return .finished
    }
}
