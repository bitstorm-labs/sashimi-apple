import UIKit

/// Helper to find locally cached images for offline mode.
/// Downloads save poster.jpg, backdrop.jpg, and series_poster.jpg per item.
/// A nil server id means the screen's item is the active server's: its
/// download is in that server's folder, or (legacy) the unscoped one.
@MainActor
enum OfflineImageHelper {
    /// Find a local poster image for an item (checks the item's download directory)
    static func posterURL(for itemId: String, serverID: String? = nil) -> URL? {
        // Try series_poster first (for episodes showing series poster), then poster
        file(["series_poster.jpg", "poster.jpg"], itemId: itemId, serverID: serverID)
    }

    /// Find a local backdrop image for an item
    static func backdropURL(for itemId: String, serverID: String? = nil) -> URL? {
        file(["backdrop.jpg"], itemId: itemId, serverID: serverID)
    }

    /// Find a local thumbnail for an episode
    static func thumbnailURL(for itemId: String, serverID: String? = nil) -> URL? {
        file(["poster.jpg"], itemId: itemId, serverID: serverID)
    }

    private static func file(_ names: [String], itemId: String, serverID: String?) -> URL? {
        DownloadFileManager.existingFile(
            named: names,
            itemId: itemId,
            serverID: serverID,
            activeServerID: SessionManager.shared.activeServerId
        )
    }
}
