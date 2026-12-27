import Foundation

/// The pictures of a title that are asked for without their tag: the title
/// page's logo, the player's logo and avatar, and those a download has none
/// of its own for. Their address stays the same when the picture changes, so
/// the cache would go on giving the old one.
@MainActor
enum UntaggedPictures {
    static func urls(itemID: String, client: JellyfinClient) -> [URL] {
        let players: [PlayerInfoBarMetrics] = [.phone, .pad]
        let logos = [ImageSizing.mobileLogoWidth] + players.map(\.logoPixelWidth)
        let posters = players.map(\.avatarPixelWidth) + DownloadArtwork.Width.allCases.map(\.pixels)
        return logos.compactMap { client.syncImageURL(itemId: itemID, imageType: "Logo", maxWidth: $0) }
            + posters.compactMap { client.syncImageURL(itemId: itemID, imageType: "Primary", maxWidth: $0) }
    }

    /// After a change to the title's pictures. Open pages ask for them again.
    static func forget(itemID: String, client: JellyfinClient) {
        for url in urls(itemID: itemID, client: client) {
            SashimiImagePipeline.shared.cache.removeCachedImage(for: SashimiImagePipeline.request(url: url))
        }
        DetailLogo.forgetMissing()
    }
}
