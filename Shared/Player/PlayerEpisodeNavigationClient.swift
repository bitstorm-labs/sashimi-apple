import Foundation

/// The small server surface needed to resolve adjacent episodes. Keeping it
/// separate from the playback client makes the transition path testable while
/// preserving the production Jellyfin client and its server identity.
protocol PlayerEpisodeNavigationClient: Sendable {
    func getPlayerItems(
        parentId: String,
        includeTypes: [ItemType],
        sortBy: String,
        limit: Int
    ) async throws -> ItemsResponse

    /// One page from `startIndex`. Clients that can't page answer the first
    /// page only (the default below).
    func getPlayerItems(
        parentId: String,
        includeTypes: [ItemType],
        sortBy: String,
        limit: Int,
        startIndex: Int
    ) async throws -> ItemsResponse
}

extension PlayerEpisodeNavigationClient {
    func getPlayerItems(
        parentId: String,
        includeTypes: [ItemType],
        sortBy: String,
        limit: Int,
        startIndex: Int
    ) async throws -> ItemsResponse {
        guard startIndex == 0 else { return ItemsResponse(items: [], totalRecordCount: 0) }
        return try await getPlayerItems(parentId: parentId, includeTypes: includeTypes, sortBy: sortBy, limit: limit)
    }

    /// Every child of `parentId`, page by page. One page of 100 cut long
    /// seasons (dailies, anime, YouTube channels) short: past the 100th
    /// episode, Previous went to the 100th and Next ended the season.
    func allPlayerItems(
        parentId: String,
        includeTypes: [ItemType],
        sortBy: String,
        pageSize: Int = 200,
        maxItems: Int = 10_000
    ) async throws -> [BaseItemDto] {
        var items: [BaseItemDto] = []
        while items.count < maxItems {
            try Task.checkCancellation()
            let page = try await getPlayerItems(
                parentId: parentId, includeTypes: includeTypes, sortBy: sortBy,
                limit: pageSize, startIndex: items.count)
            items += page.items
            if page.items.isEmpty || page.items.count < pageSize || items.count >= page.totalRecordCount { break }
        }
        return items
    }
}

/// Keeps the transition decision testable without replacing the production
/// AVPlayer setup. The app leaves this nil and uses `PlayerViewModel.loadMedia`.
@MainActor
protocol PlayerTransitionLoader: AnyObject {
    func load(item: BaseItemDto, startFromBeginning: Bool) async
}

extension JellyfinClient: PlayerEpisodeNavigationClient {
    func getPlayerItems(
        parentId: String,
        includeTypes: [ItemType],
        sortBy: String,
        limit: Int
    ) async throws -> ItemsResponse {
        try await getItems(
            parentId: parentId,
            includeTypes: includeTypes,
            sortBy: sortBy,
            limit: limit
        )
    }

    func getPlayerItems(
        parentId: String,
        includeTypes: [ItemType],
        sortBy: String,
        limit: Int,
        startIndex: Int
    ) async throws -> ItemsResponse {
        try await getItems(
            parentId: parentId,
            includeTypes: includeTypes,
            sortBy: sortBy,
            limit: limit,
            startIndex: startIndex
        )
    }
}
