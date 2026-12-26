import Foundation

/// Plex artwork. Every image goes through the server's photo transcoder so
/// sizes match what Jellyfin's `maxWidth` gave the screens. The account token
/// is never part of the URL: `SashimiImagePipeline` adds `X-Plex-Token`.
extension PlexClient {
    nonisolated func syncImageURL(itemId: String, imageType: String, maxWidth: Int, tag: String?, serverURL: URL?) -> URL? {
        let path: String
        let height: Int
        switch imageType {
        case "Primary":
            path = "thumb"
            height = maxWidth * 3 / 2
        case "Backdrop", "Thumb":
            path = "art"
            height = maxWidth * 9 / 16
        case "Logo":
            path = "clearLogo"
            height = maxWidth / 2
        default:
            return nil
        }
        guard PictureAddress.isPlain(itemId) else { return nil }
        var source = "/library/metadata/\(itemId)/\(path)"
        // A collection's version comes with a size of its own behind it.
        // Without a version, the server sends the picture as it is now.
        if let version = tag?.prefix(while: { $0 != "?" }), PictureAddress.isPlain(String(version)) { source += "/\(version)" }
        return Self.transcodeURL(base: serverURL ?? baseURL, path: source, width: maxWidth, height: height)
    }

    /// Plex has no person image route of its own. Cast thumbs are absolute
    /// https addresses on plex.tv carried in `tag`; anything else has no picture.
    nonisolated func personImageURL(personId: String, maxWidth: Int, tag: String?, serverURL: URL?) -> URL? {
        guard let tag, let url = URL(string: tag), url.scheme?.lowercased() == "https",
              let host = url.host(percentEncoded: true)?.lowercased(), host == "plex.tv" || host.hasSuffix(".plex.tv"),
              !host.contains("%"), url.port == nil || url.port == 443,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    /// `{base}/photo/:/transcode?width=W&height=H&minSize=1&upscale=1&url=<path>`
    static func transcodeURL(base: URL, path: String, width: Int, height: Int) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = basePath + "/photo/:/transcode"
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encodedPath = path.addingPercentEncoding(withAllowedCharacters: unreserved) ?? path
        components.percentEncodedQuery = "width=\(width)&height=\(height)&minSize=1&upscale=1&url=\(encodedPath)"
        return components.url
    }
}
