import Foundation

/// The addresses the app asks its servers for pictures at. A server's sign-in
/// goes with these and no others (`SashimiImagePipeline`).
///
/// Jellyfin, after the server's own address:
/// - `/Items/{id}/Images/{type}`: posters, backdrops, logos, cast; with a
///   number after it, one of several backdrops
/// - `/Users/{id}/Images/Primary`: people's own pictures
/// - `/Videos/{id}/Trickplay/{width}/{sheet}.jpg`: scrub pictures
/// - `/VirtualChannels/{id}/Logo` and `/VirtualChannels/Logos/{key}`: channel logos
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
        if let end = tail(path, 5), end[0] == "Items", isPlain(end[1]), end[2] == "Images", jellyfinTypes.contains(end[3]),
           isNumber(end[4]) {
            return 5
        }
        if let end = tail(path, 5), end[0] == "Videos", isPlain(end[1]), end[2] == "Trickplay", isNumber(end[3]),
           end[4].hasSuffix(".jpg"), isNumber(String(end[4].dropLast(4))) {
            return 5
        }
        if let end = tail(path, 3), end[0] == "VirtualChannels", isPlain(end[1]), isPlain(end[2]),
           end[1] == "Logos" || end[2] == "Logo" {
            return 3
        }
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

/// A picture somewhere on the web, whose whole address a server gave: the cast
/// on a Plex server. It is loaded without a sign-in
/// (`SashimiImagePipeline.request(webPicture:)`), and a redirect leads only
/// to another one (`CredentialRedirectGuard`).
enum WebPicture {
    /// Nil unless `address` is an https one on the web: not on a saved server
    /// or in the home network, and not one the app makes itself.
    static func url(_ address: String?) -> URL? {
        address.flatMap(URL.init(string:)).flatMap { isOne($0) ? $0 : nil }
    }

    static func isOne(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host, !host.isEmpty,
              host.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-._:".unicodeScalars.contains($0)) })
        else { return false }
        return !isAtHome(url) && !SashimiImagePipeline.isOnSavedServer(url) && PictureAddress(url) == nil
    }

    private static let mark = "sashimi.webPicture"

    /// `request` marked as one for such a picture. The mark stays in the app:
    /// it is no header.
    static func marked(_ request: URLRequest) -> URLRequest {
        guard let marked = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else { return request }
        URLProtocol.setProperty(true, forKey: mark, in: marked)
        return marked as URLRequest
    }

    static func isMarked(_ request: URLRequest) -> Bool {
        URLProtocol.property(forKey: mark, in: request) != nil
    }

    /// Whether the address itself says it is on this device or this network,
    /// however its numbers are written.
    private static func isAtHome(_ url: URL) -> Bool {
        switch HostAddress(url) {
        case nil: return true
        case .number(let bytes) where bytes.count == 4: return isPrivate(bytes)
        case .number(let bytes):
            return bytes[0..<12].allSatisfy { $0 == 0 }                       // :: and ::1
                || bytes.starts(with: [0x00, 0x64, 0xFF, 0x9B, 0x00, 0x01])   // 64:ff9b:1::
                || bytes[0] & 0xFE == 0xFC                                    // fc00:: and fd00::
                || (bytes[0] == 0xFE && bytes[1] & 0x80 != 0)                 // fe80:: and fec0::
        case .name(let name):
            // One word, or an ending that home networks and Plex servers use.
            let endings = [".localhost", ".local", ".lan", ".home.arpa", ".internal", ".plex.direct"]
            return !name.contains(".") || endings.contains { name.hasSuffix($0) }
        }
    }

    private static func isPrivate(_ octets: [UInt8]) -> Bool {
        switch (octets[0], octets[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (172, 16...31), (192, 168), (100, 64...127): return true
        default: return false
        }
    }
}

/// The host of an address: a name, or a number by its value, so that two ways
/// to write one number are the same. An IPv6 number that stands for an IPv4
/// one is that one.
enum HostAddress: Equatable {
    case name(String)
    /// 4 bytes or 16.
    case number([UInt8])

    init?(_ url: URL) {
        guard var host = url.host?.lowercased() else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return nil }
        var v4 = in_addr()
        var v6 = in6_addr()
        if inet_aton(host, &v4) == 1 {
            self = .number(withUnsafeBytes(of: v4) { Array($0) })
        } else if inet_pton(AF_INET6, host, &v6) == 1 {
            let bytes = withUnsafeBytes(of: v6) { Array($0) }
            self = .number(Self.ipv4(in: bytes) ?? bytes)
        } else {
            self = .name(host)
        }
    }

    private static func ipv4(in bytes: [UInt8]) -> [UInt8]? {
        if bytes.starts(with: [0x20, 0x02]) { return Array(bytes[2..<6]) }   // 2002:
        let zeros = [UInt8](repeating: 0, count: 8)
        let prefixes = [
            zeros + [0x00, 0x00, 0xFF, 0xFF],                                // ::ffff:
            zeros + [0xFF, 0xFF, 0x00, 0x00],                                // ::ffff:0:
            [0x00, 0x64, 0xFF, 0x9B] + zeros                                 // 64:ff9b::
        ]
        return prefixes.contains { bytes.starts(with: $0) } ? Array(bytes[12...]) : nil
    }
}
