import Foundation

/// The "N new" badges on a TV library's Recently Added row: each series'
/// unplayed episode count, keyed by series id. Only counts of one or more.
enum SeriesUnplayedCounts {
    static func load(seriesIds: [String], client: any MediaServerClient) async -> [String: Int] {
        guard !seriesIds.isEmpty else { return [:] }
        let series: [BaseItemDto]
        if let jellyfin = client as? JellyfinClient {
            // One request for the whole row: a `getItem` per series was up
            // to 20 requests in a row every time the row loaded.
            series = (try? await jellyfin.getItemsWithUserData(itemIds: seriesIds)) ?? []
        } else {
            // Plex has no by-ids request; its rows are small.
            var fetched: [BaseItemDto] = []
            for seriesId in seriesIds {
                if let item = try? await client.getItem(itemId: seriesId) { fetched.append(item) }
            }
            series = fetched
        }
        var counts: [String: Int] = [:]
        for item in series {
            if let unplayed = item.userData?.unplayedItemCount, unplayed >= 1 {
                counts[item.id] = unplayed
            }
        }
        return counts
    }
}
