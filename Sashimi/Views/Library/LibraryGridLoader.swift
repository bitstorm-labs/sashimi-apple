import Foundation

/// The pages of one library grid: the first page, the next page as the grid
/// scrolls, the rest of the library for an A-Z jump, and the single item
/// refreshed after a detail view closes.
///
/// Lives outside `LibraryDetailView` so the paging rules can be tested
/// against a scripted client; the view owns one per library.
@MainActor
final class LibraryGridLoader: ObservableObject {
    /// The ordering and filter every page is asked for.
    struct Query: Equatable {
        var sortBy: String
        var sortOrder: String
        // swiftlint:disable:next discouraged_optional_boolean
        var isPlayed: Bool? // nil = no filter
        // swiftlint:disable:next discouraged_optional_boolean
        var isFavorite: Bool? // nil = no filter
    }

    @Published private(set) var items: [BaseItemDto] = []
    @Published private(set) var isLoading = true
    @Published private(set) var isLoadingMore = false
    @Published private(set) var totalCount = 0
    /// The first page failed; the grid shows a retry instead of "empty".
    @Published private(set) var loadFailed = false

    /// Bumped whenever the sort/filter changes, so a page that was already in
    /// flight can tell it belongs to a superseded ordering.
    private var loadGeneration = 0

    private let parentId: String
    private let includeTypes: [ItemType]?
    private let pageSize: Int
    private let clientProvider: @MainActor () -> any MediaLibraryClient
    private let showError: @MainActor (String) -> Void

    init(
        parentId: String,
        includeTypes: [ItemType]?,
        pageSize: Int = 50,
        clientProvider: @escaping @MainActor () -> any MediaLibraryClient = { SessionManager.shared.currentClient },
        showError: @escaping @MainActor (String) -> Void = { ToastManager.shared.show($0) }
    ) {
        self.parentId = parentId
        self.includeTypes = includeTypes
        self.pageSize = pageSize
        self.clientProvider = clientProvider
        self.showError = showError
    }

    var hasMore: Bool { items.count < totalCount }

    private func page(_ query: Query, limit: Int, startIndex: Int) async throws -> ItemsResponse {
        try await clientProvider().getItems(
            parentId: parentId,
            includeTypes: includeTypes,
            sortBy: query.sortBy,
            sortOrder: query.sortOrder,
            limit: limit,
            startIndex: startIndex,
            isPlayed: query.isPlayed,
            isFavorite: query.isFavorite
        )
    }

    /// The first page, unless one is already loaded.
    func loadItems(_ query: Query) async {
        guard items.isEmpty else { return }

        isLoading = true
        loadFailed = false
        // Two quick Sort/Filter presses each start a first page. Only the
        // newest may land: the older one answering last used to put the old
        // order under the new header.
        let generation = loadGeneration
        do {
            let response = try await page(query, limit: pageSize, startIndex: 0)
            guard generation == loadGeneration else { return }
            items = response.items
            totalCount = response.totalRecordCount
        } catch is CancellationError {
            // Ignore
        } catch {
            guard generation == loadGeneration else { return }
            loadFailed = true
            showError(String(localized: "Failed to load library items"))
        }
        isLoading = false
    }

    /// Starts over from the first page in a new sort/filter.
    func reload(_ query: Query) async {
        // Invalidate any page already in flight: its startIndex was computed
        // from the pre-reset count and against the OLD ordering, so appending
        // it would interleave two sorts and duplicate rows.
        loadGeneration &+= 1
        items = []
        totalCount = 0
        loadFailed = false
        await loadItems(query)
    }

    /// The next page, as the grid nears its end.
    func loadMoreItems(_ query: Query) async {
        guard !isLoadingMore && hasMore else { return }

        isLoadingMore = true
        // Cleared on every way out, the dropped stale page included: left set,
        // paging and the A-Z jump stopped for good and the spinner stayed.
        defer { isLoadingMore = false }
        let generation = loadGeneration
        do {
            let response = try await page(query, limit: pageSize, startIndex: items.count)
            // Sort/filter changed while this page was in flight -- discard it.
            guard generation == loadGeneration else { return }
            items.append(contentsOf: response.items)
        } catch is CancellationError {
            // Ignore
        } catch {
            showError(String(localized: "Failed to load more items"))
        }
    }

    /// Everything not yet loaded, so an A-Z jump can reach any letter.
    func loadAllRemainingItems(_ query: Query) async {
        guard !isLoadingMore && items.count < totalCount else { return }
        isLoadingMore = true
        defer { isLoadingMore = false } // see loadMoreItems
        let generation = loadGeneration
        do {
            let response = try await page(query, limit: totalCount - items.count, startIndex: items.count)
            // Sort/filter changed mid-flight -- this page is from the old ordering.
            guard generation == loadGeneration else { return }
            items.append(contentsOf: response.items)
        } catch {
            // Silent fail — alphabet jump is best-effort
        }
    }

    /// Refresh the single item the user just came back from.
    ///
    /// This used to do what its comment said it didn't: request `limit:
    /// items.count, startIndex: 0` -- the entire loaded grid, with
    /// `Fields=...,MediaStreams` -- and replace the whole array. With 500 items
    /// scrolled in, backing out of a detail view issued one request for 500 full
    /// items and made every `BaseItemDto` a new value, so every cell re-evaluated
    /// and every visible image reloaded. That is the most repeated interaction in
    /// the app.
    ///
    /// Only watched/favourite state can have changed, and only for the item that
    /// was open, so fetch just that one and patch it in place.
    func refreshItem(id: String) async {
        guard items.contains(where: { $0.id == id }) else { return }
        do {
            let refreshed = try await clientProvider().getItem(itemId: id)
            // Look the item up again: a load can land while the detail view
            // is up, moving it or (after a sort change) dropping it. Writing
            // to the old index then replaced another title, or crashed on an
            // emptied grid.
            if let current = items.firstIndex(where: { $0.id == id }) {
                items[current] = refreshed
            }
        } catch {
            // Silent fail - non-critical refresh
        }
    }
}
