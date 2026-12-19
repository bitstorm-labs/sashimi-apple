import Foundation

/// Artwork addresses that a server (Jellyfin plugin, Seerr) hands over as
/// strings. They go straight to the image pipeline, so only a plain web
/// address is accepted: http or https, a host, and no user info. Anything
/// else (`file:`, custom schemes, credentials in the address) is dropped and
/// the view shows its placeholder.
enum RemoteImageURL {
    static func parse(_ string: String?) -> URL? {
        guard let string, let url = URL(string: string),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return url
    }
}
