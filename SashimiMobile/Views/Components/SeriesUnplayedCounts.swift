import Foundation

/// The "N new" badges on a TV library's Recently Added row: each series'
/// unplayed episode count, keyed by series id. Only counts of one or more.
enum SeriesUnplayedCounts {
    static func load(seriesIds: [String], client: any MediaServerClient) async -> [String: Int] {
        var counts: [String: Int] = [:]
        for seriesId in seriesIds {
            if let series = try? await client.getItem(itemId: seriesId),
               let unplayed = series.userData?.unplayedItemCount, unplayed >= 1 {
                counts[seriesId] = unplayed
            }
        }
        return counts
    }
}
