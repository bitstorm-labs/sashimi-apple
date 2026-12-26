import Foundation

/// The addresses the app asks its servers for pictures at. A server's sign-in
/// goes with these and no others (`SashimiImagePipeline`).
///
/// Jellyfin, after the server's own address:
/// - `/Items/{id}/Images/{type}`: posters, backdrops, logos, cast
/// - `/Users/{id}/Images/Primary`: people's own pictures
/// - `/Videos/{id}/Trickplay/{width}/{sheet}.jpg`: scrub pictures
/// - `/VirtualChannels/{id}/Logo`: channel logos
///
/// Plex:
/// - `/photo/:/transcode`: a title's poster, backdrop or logo, sized by the server
/// - `/library/parts/{id}/indexes/sd/{ms}`: scrub pictures
///
/// Compared as written: an address that says the same in another way isn't one.
/// A new kind of picture has to be added here, or it is asked for without the
/// sign-in.
struct PictureAddress: Equatable {
    let kind: ServerKind
    /// The path in front of the picture's own, still percent-encoded and
    /// without a slash at the end: the server's, if it has one.
    let base: String

    /// Nil when `url` isn't a picture's address on any server.
    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        let path = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if let length = Self.jellyfinLength(path) {
            kind = .jellyfin
            base = path.dropLast(length).joined(separator: "/")
        } else if let length = Self.plexLength(path, parts) {
            kind = .plex
            base = path.dropLast(length).joined(separator: "/")
        } else {
            return nil
        }
    }

    /// Whether this is a picture of the server at `server`. Scheme, host and
    /// port are the caller's to compare.
    func isUnder(_ server: URL) -> Bool {
        var path = URLComponents(url: server, resolvingAgainstBaseURL: true)?.percentEncodedPath ?? ""
        while path.hasSuffix("/") { path.removeLast() }
        return path == base
    }

    /// Whether `text` is an id or a version as the servers write them, with
    /// nothing in it that means something in an address.
    static func isPlain(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy {
            switch $0 {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"):
                return true
            default:
                return false
            }
        }
    }

    /// Every type the screens ask for (`syncImageURL`).
    private static let jellyfinTypes: Set<String> = ["Primary", "Backdrop", "Thumb", "Logo", "Banner", "Art", "Screenshot"]

    /// How many parts at the end of `path` are a Jellyfin picture's own.
    private static func jellyfinLength(_ path: [String]) -> Int? {
        if let end = tail(path, 4), end[2] == "Images", isPlain(end[1]) {
            if end[0] == "Items", jellyfinTypes.contains(end[3]) { return 4 }
            if end[0] == "Users", end[3] == "Primary" { return 4 }
        }
        // The same with a slash after it: how Seerr gives a person's picture.
        if let end = tail(path, 5), end[0] == "Users", isPlain(end[1]), end[2] == "Images", end[3] == "Primary", end[4].isEmpty {
            return 5
        }
        if let end = tail(path, 5), end[0] == "Videos", isPlain(end[1]), end[2] == "Trickplay", isNumber(end[3]),
           end[4].hasSuffix(".jpg"), isNumber(String(end[4].dropLast(4))) {
            return 5
        }
        if let end = tail(path, 3), end[0] == "VirtualChannels", isPlain(end[1]), end[2] == "Logo" { return 3 }
        return nil
    }

    /// The same for a Plex picture.
    private static func plexLength(_ path: [String], _ parts: URLComponents) -> Int? {
        if tail(path, 3) == ["photo", ":", "transcode"] { return isSized(parts.queryItems ?? []) ? 3 : nil }
        if let end = tail(path, 6), end[0] == "library", end[1] == "parts", isNumber(end[2]),
           end[3] == "indexes", end[4] == "sd", isNumber(end[5]), parts.percentEncodedQuery == nil {
            return 6
        }
        return nil
    }

    /// Whether the server is asked to size one of its own titles' pictures:
    /// exactly what `PlexClient.transcodeURL` asks.
    private static func isSized(_ query: [URLQueryItem]) -> Bool {
        let values = Dictionary(query.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        guard query.count == 5, values.count == 5,
              ["width", "height", "minSize", "upscale"].allSatisfy({ isNumber(values[$0] ?? "") }),
              let source = values["url"] else { return false }
        let path = source.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return (path.count == 5 || path.count == 6) && Array(path[0...2]) == ["", "library", "metadata"]
            && isPlain(path[3]) && ["thumb", "art", "clearLogo"].contains(path[4])
            && (path.count == 5 || isPlain(path[5]))
    }

    /// The last `count` parts, when there is a slash in front of them.
    private static func tail(_ path: [String], _ count: Int) -> [String]? {
        path.count > count ? Array(path.suffix(count)) : nil
    }

    private static func isNumber(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
    }
}
