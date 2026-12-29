import Foundation

/// The pages of one library grid: the first page, the next page as the grid
/// scrolls, the rest of the library for an A-Z jump, and the single item
/// refreshed after a detail view closes. Also what is inside one collection
/// or folder (`init(contentsOf:type:)`).
///
/// Lives outside the views (tvOS `LibraryDetailView`, iPhone/iPad/Mac
/// `MobileLibraryBrowseView`) so the paging rules can be tested against a
/// scripted client; each view owns one per library.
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
        /// Matched by the server, over the whole library.
        var searchTerm: String?

        /// Marking an item watched or a favorite can take it out of this list.
        var filtersByUserState: Bool { isPlayed != nil || isFavorite != nil }

        /// Asks for part of the library rather than for all of it.
        var isNarrowed: Bool { filtersByUserState || searchTerm != nil }

        /// For `init(contentsOf:type:)`, which has its own order.
        static let contents = Query(sortBy: "", sortOrder: "")
    }

    @Published private(set) var items: [BaseItemDto] = []
    @Published private(set) var isLoading = true
    @Published private(set) var isLoadingMore = false
    @Published private(set) var totalCount = 0
    /// The first page failed; the grid shows a retry instead of "empty".
    @Published private(set) var loadFailed = false
    /// The latest next page failed; what loaded before it stays.
    @Published private(set) var loadMoreFailed = false
    /// The collection or folder isn't on the server any more.
    @Published private(set) var isGone = false

    /// Where the next page starts in the server's list. Not `items.count`: an
    /// item the server moved between two pages comes twice and is kept once.
    private var nextIndex = 0
    /// The server had nothing past `nextIndex`, whatever its total says.
    private var reachedEnd = false

    /// Bumped whenever the sort/filter changes, so a page that was already in
    /// flight can tell it belongs to a superseded ordering.
    private var loadGeneration = 0

    private let parentId: String
    private let includeTypes: [ItemType]?
    /// What is directly inside `parentId`, not everything below it.
    private let isContents: Bool
    private let contentsSort: ContentsSort?
    /// The library shows its folders (`showsFolders(collectionType:)`).
    private let showsFolders: Bool
    private let pageSize: Int
    private let clientProvider: @MainActor () -> any MediaLibraryClient
    private let showError: @MainActor (String) -> Void

    /// A library's grid.
    convenience init(
        libraryId: String,
        collectionType: String?,
        pageSize: Int = 50,
        clientProvider: @escaping @MainActor () -> any MediaLibraryClient = { SessionManager.shared.currentClient },
        showError: @escaping @MainActor (String) -> Void
    ) {
        self.init(
            parentId: libraryId, includeTypes: Self.includeTypes(for: collectionType),
            showsFolders: Self.showsFolders(collectionType: collectionType),
            pageSize: pageSize, clientProvider: clientProvider, showError: showError
        )
    }

    init(
        parentId: String,
        includeTypes: [ItemType]?,
        showsFolders: Bool = false,
        pageSize: Int = 50,
        clientProvider: @escaping @MainActor () -> any MediaLibraryClient = { SessionManager.shared.currentClient },
        showError: @escaping @MainActor (String) -> Void
    ) {
        self.parentId = parentId
        self.includeTypes = includeTypes
        isContents = false
        contentsSort = nil
        self.showsFolders = showsFolders
        self.pageSize = pageSize
        self.clientProvider = clientProvider
        self.showError = showError
    }

    /// What is inside a collection or folder, a level at a time.
    init(
        contentsOf containerId: String,
        type: ItemType?,
        pageSize: Int = 50,
        clientProvider: @escaping @MainActor () -> any MediaLibraryClient,
        showError: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        parentId = containerId
        includeTypes = nil
        isContents = true
        contentsSort = .inside(type)
        showsFolders = false
        self.pageSize = pageSize
        self.clientProvider = clientProvider
        self.showError = showError
    }

    /// `totalCount` once the server has answered.
    var knownCount: Int? { isLoading || loadFailed ? nil : totalCount }

    /// The item types a library grid asks for. A show library asks for
    /// series, which Plex maps to `type=2`: its Watched filter
    /// (`unwatchedLeaves=0`) only works with that type.
    nonisolated static func includeTypes(for collectionType: String?) -> [ItemType]? {
        switch collectionType {
        case "tvshows": [.series]
        case "movies": [.movie]
        default: nil
        }
    }

    /// Mixed libraries (Jellyfin gives those no type) and Home Videos open one
    /// level at a time. Everything below at once put folders, their films, a
    /// show and each of its episodes side by side (#1160).
    nonisolated static func showsFolders(collectionType: String?) -> Bool {
        [nil, "mixed", "homevideos"].contains(collectionType?.lowercased())
    }

    /// What a library with folders is asked for while a filter or search is
    /// on: a flat list of the whole library. On one level, Watched doesn't
    /// list a watched film inside a folder but does list an empty folder, and
    /// Favorites leaves out everything inside one (Jellyfin 12.4).
    nonisolated private static func flatTypes(_ query: Query) -> [ItemType] {
        let titles: [ItemType] = [.movie, .series, .video, .audio]
        // A favorite or a search match can be a folder or an episode too.
        // Watched and Unwatched would list every episode next to its show.
        guard query.isPlayed == nil else { return titles }
        return titles + [.season, .episode, .folder, .photoAlbum]
    }

    var hasMore: Bool { nextIndex < totalCount && !reachedEnd }

    /// Whether `id` is close enough to the end that the next page should load.
    func isNearEnd(_ id: String, within count: Int = 20) -> Bool {
        items.suffix(count).contains { $0.id == id }
    }

    private func page(_ query: Query, limit: Int, startIndex: Int) async throws -> ItemsResponse {
        if isContents {
            return try await clientProvider().getContents(
                of: parentId, sort: contentsSort, limit: limit, startIndex: startIndex
            )
        }
        if showsFolders, !query.isNarrowed {
            return try await clientProvider().getContents(
                of: parentId, sort: ContentsSort(by: query.sortBy, order: query.sortOrder),
                limit: limit, startIndex: startIndex
            )
        }
        return try await clientProvider().getItems(
            parentId: parentId,
            includeTypes: showsFolders ? Self.flatTypes(query) : includeTypes,
            sortBy: query.sortBy,
            sortOrder: query.sortOrder,
            limit: limit,
            startIndex: startIndex,
            isPlayed: query.isPlayed,
            isFavorite: query.isFavorite,
            searchTerm: query.searchTerm
        )
    }

    /// The page after what is loaded, and where it started.
    ///
    /// In a watched or favorite filter the list shrinks as items are marked:
    /// 3 of the first 100 unwatched watched since, and the server's "from 100"
    /// skips 3 titles. So the page starts on the last item already loaded, and
    /// steps back while it doesn't join up with what is shown.
    private func nextPage(_ query: Query, limit: Int) async throws -> (start: Int, response: ItemsResponse) {
        guard query.filtersByUserState else {
            return (nextIndex, try await page(query, limit: limit, startIndex: nextIndex))
        }
        let loaded = Set(items.map(\.id))
        // Stepping back widens the page, so it still reaches as far.
        let end = nextIndex + limit
        var start = max(0, nextIndex - 1)
        while true {
            let response = try await page(query, limit: end - start, startIndex: start)
            if start == 0 || response.items.contains(where: { loaded.contains($0.id) }) { return (start, response) }
            start = max(0, start - limit)
        }
    }

    private func append(_ page: (start: Int, response: ItemsResponse)) {
        let loaded = Set(items.map(\.id))
        let new = page.response.items.filter { !loaded.contains($0.id) }
        let end = page.start + page.response.items.count
        reachedEnd = new.isEmpty && end <= nextIndex
        nextIndex = end
        totalCount = page.response.totalRecordCount
        items.append(contentsOf: new)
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
            showFirstPage(response)
        } catch where Task.isCancelled {
            // No answer, so still loading: ending it here showed a full
            // collection as empty. The view's task runs again if it comes back.
            return
        } catch {
            let gone = await isContainerGone()
            // Another load of the same page may have succeeded meanwhile.
            guard generation == loadGeneration, items.isEmpty else { return }
            isGone = gone
            loadFailed = true
            // A collection's page says so itself.
            if !isContents { showError(String(localized: "Failed to load library items")) }
        }
        isLoading = false
    }

    private func showFirstPage(_ response: ItemsResponse) {
        loadFailed = false
        isGone = false
        items = response.items
        nextIndex = response.items.count
        reachedEnd = response.items.isEmpty
        totalCount = response.totalRecordCount
    }

    /// Pull to refresh: what is shown stays until the new first page is here,
    /// also when that fails. A task of its own, because SwiftUI may cancel the
    /// refresh when the page redraws.
    func refresh(_ query: Query) async {
        await Task { await refreshFirstPage(query) }.value
    }

    private func refreshFirstPage(_ query: Query) async {
        guard !items.isEmpty else { return await reload(query) }
        // A next page in flight belongs to the old list; see `reload`.
        loadGeneration &+= 1
        isLoadingMore = false
        loadMoreFailed = false
        let generation = loadGeneration
        do {
            let response = try await page(query, limit: pageSize, startIndex: 0)
            guard generation == loadGeneration else { return }
            // Scrolling may have asked for the old list's next page meanwhile.
            // Added after the new first page, it would leave a gap.
            loadGeneration &+= 1
            isLoadingMore = false
            showFirstPage(response)
        } catch {
            let gone = await isContainerGone()
            guard generation == loadGeneration else { return }
            isGone = gone
        }
    }

    /// Starts over from the first page in a new sort/filter.
    func reload(_ query: Query) async {
        // Invalidate any page already in flight: its startIndex was computed
        // from the pre-reset count and against the OLD ordering, so appending
        // it would interleave two sorts and duplicate rows.
        loadGeneration &+= 1
        items = []
        nextIndex = 0
        reachedEnd = false
        totalCount = 0
        loadFailed = false
        isGone = false
        loadMoreFailed = false
        // The page in flight no longer counts: the new order pages by itself.
        isLoadingMore = false
        await loadItems(query)
    }

    /// The next page, as the grid nears its end.
    func loadMoreItems(_ query: Query) async {
        guard !isLoadingMore && hasMore else { return }

        isLoadingMore = true
        loadMoreFailed = false
        // Cleared on every way out: left set, paging and the A-Z jump stopped
        // for good and the spinner stayed. `reload` clears it for a page it
        // supersedes, which must not end the newer order's own loading here.
        let generation = loadGeneration
        defer { if generation == loadGeneration { isLoadingMore = false } }
        do {
            let next = try await nextPage(query, limit: pageSize)
            // Sort/filter changed while this page was in flight -- discard it.
            guard generation == loadGeneration else { return }
            append(next)
        } catch is CancellationError {
            // Ignore
        } catch {
            guard generation == loadGeneration else { return }
            loadMoreFailed = true
            showError(String(localized: "Failed to load more items"))
        }
    }

    /// Everything not yet loaded, so an A-Z jump can reach any letter.
    func loadAllRemainingItems(_ query: Query) async {
        let generation = loadGeneration
        // The grid's own next page may be on its way; the letter still counts.
        while isLoadingMore, !Task.isCancelled {
            for await isLoading in $isLoadingMore.values where !isLoading { break }
        }
        guard generation == loadGeneration, !Task.isCancelled, hasMore else { return }
        isLoadingMore = true
        loadMoreFailed = false
        defer { if generation == loadGeneration { isLoadingMore = false } } // see loadMoreItems
        do {
            // Normally one page; more only if the server gave less than asked.
            while hasMore {
                let rest = try await nextPage(query, limit: totalCount - nextIndex)
                // Sort/filter changed mid-flight -- this page is from the old ordering.
                guard generation == loadGeneration else { return }
                append(rest)
            }
        } catch where Task.isCancelled {
            // Ignore
        } catch {
            // tvOS stays where it is; iPhone, iPad and Mac offer Retry.
            if generation == loadGeneration { loadMoreFailed = true }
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
            // Deleted while it was open. Anything else is a non-critical
            // refresh that failed: the item stays as it was.
            if Self.isNotFound(error) { remove(id) }
        }
    }

    /// Asked after a failed page: Jellyfin answers a deleted collection's
    /// contents with 400, as it does other errors, and the item itself with 404.
    private func isContainerGone() async -> Bool {
        guard isContents else { return false }
        do {
            _ = try await clientProvider().getItem(itemId: parentId)
            return false
        } catch {
            return Self.isNotFound(error)
        }
    }

    /// Only the server saying the item is gone, never a lost connection.
    private static func isNotFound(_ error: Error) -> Bool {
        if case JellyfinError.httpError(statusCode: 404) = error { return true }
        return error as? PlexError == .httpStatus(404)
    }

    /// The server's list is one shorter too, so the next page moves up by one.
    private func remove(_ id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        nextIndex = max(0, nextIndex - 1)
        totalCount = max(0, totalCount - 1)
    }
}
