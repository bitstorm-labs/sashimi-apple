import Foundation
import Nuke
import os

private let scopedServerRequestHeader = "X-Sashimi-Scoped-Server"

/// Adds the active Jellyfin token to artwork requests without putting it in
/// the URL. Jellyfin protects image endpoints just like its JSON API, while
/// Nuke's default loader only knows about the URL and therefore sent these
/// requests unauthenticated.
private final class JellyfinImageDataLoader: DataLoading, @unchecked Sendable {
    private let loader: DataLoader

    init(configuration: URLSessionConfiguration, delegate: URLSessionDelegate) {
        loader = DataLoader(configuration: configuration)
        loader.delegate = delegate
    }

    // Closure parameters deliberately carry no `@Sendable`: Nuke's `DataLoading`
    // declares them without it, and marking them `@Sendable` here is *stricter*
    // than the requirement, so the conformance doesn't match (an error under the
    // Swift 6 language mode). They are handed straight to `DataLoader`, whose own
    // conformance has the same signature.
    func loadData(
        with request: URLRequest,
        didReceiveData: @escaping (Data, URLResponse) -> Void,
        completion: @escaping (Error?) -> Void
    ) -> any Cancellable {
        var authorizedRequest = request
        let isExplicitlyScoped = authorizedRequest.value(forHTTPHeaderField: scopedServerRequestHeader) == "true"
        if !isExplicitlyScoped,
           authorizedRequest.value(forHTTPHeaderField: "X-Emby-Token") == nil,
           // Already authorized the client's way (trickplay sheets).
           authorizedRequest.value(forHTTPHeaderField: "Authorization") == nil,
           authorizedRequest.value(forHTTPHeaderField: "X-Plex-Token") == nil,
           let credential = SashimiImagePipeline.credential(for: request.url) {
            authorizedRequest.setValue(credential.token, forHTTPHeaderField: credential.header)
        }
        authorizedRequest.setValue(nil, forHTTPHeaderField: scopedServerRequestHeader)
        return loader.loadData(
            with: authorizedRequest,
            didReceiveData: didReceiveData,
            completion: completion
        )
    }
}

/// The address each live `PlexClient` currently talks to, so artwork URLs
/// built after a `repoint` still resolve to that server's token. `PlexClient`
/// updates it in `init` and `repoint`; `SessionManager` removes a server's
/// entry when the server is removed.
enum PlexLiveAddresses {
    private static let addresses = OSAllocatedUnfairLock(initialState: [String: URL]())

    static func set(_ url: URL, for serverID: String) {
        addresses.withLock { $0[serverID] = url }
    }

    static func url(for serverID: String) -> URL? {
        addresses.withLock { $0[serverID] }
    }

    static func remove(for serverID: String) {
        addresses.withLock { $0[serverID] = nil }
    }
}

/// The app's shared Nuke image pipeline.
///
/// Two things this exists to fix, both of which the tvOS target had because it
/// rendered every image through SwiftUI `AsyncImage`:
///
/// 1. **No decoded-image cache.** `AsyncImage` caches nothing, so every time a
///    view was re-instantiated the image was re-downloaded and re-decoded. The
///    codebase churns image identity deliberately (`.id(currentItem.id)`,
///    `.id(refreshID)`, and the fallback-probe ids inside `AsyncItemImage`), so
///    posters visibly re-flashed to placeholders on every scroll-back and every
///    return from a detail screen.
///
/// 2. **It bypassed the certificate trust delegate.** `AsyncImage` uses
///    `URLSession.shared`, which never sees `CertificateValidationDelegate`. On
///    a self-signed server the API worked — rows populated, playback started —
///    while every poster, backdrop, logo and avatar was a permanent grey
///    placeholder with no error shown.
///
/// The pipeline therefore loads through a session carrying the *same* delegate
/// instance as `JellyfinClient`, so there is exactly one trust policy.
enum SashimiImagePipeline {
    /// The loader's session delegate: `JellyfinClient`'s trust policy, and no
    /// token header on a redirect to another server (an artwork URL may
    /// redirect anywhere; the header would otherwise follow it).
    static let sessionDelegate = CredentialRedirectGuard(trust: JellyfinClient.shared.certificateDelegate)

    static let shared: ImagePipeline = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = true
        // Nuke owns caching (memory + its own disk cache), so URLCache would
        // only duplicate bytes on disk.
        configuration.urlCache = nil

        let dataLoader = JellyfinImageDataLoader(
            configuration: configuration,
            delegate: sessionDelegate
        )

        return ImagePipeline {
            $0.dataLoader = dataLoader
            $0.dataCache = try? DataCache(name: "com.mondominator.sashimi.images")
            $0.imageCache = ImageCache.shared
            // Artwork is immutable for a given item+tag, and Jellyfin serves it
            // without useful cache headers, so honouring the response would mean
            // re-fetching constantly.
            $0.dataCachePolicy = .storeAll
        }
    }()

    /// Discards every cached image (disk and memory) once per
    /// `ImageCacheReset.currentVersion`. Call at launch, before any image loads.
    static func resetCachesIfNeeded() {
        ImageCacheReset.runIfNeeded { shared.cache.removeAll() }
    }

    /// How many times `removeAllCachedImages` ran (tests).
    @MainActor private(set) static var removeAllCount = 0

    /// Drops every cached image, memory and disk: an account has left the
    /// device, and its library's artwork goes with it.
    @MainActor
    static func removeAllCachedImages() {
        removeAllCount += 1
        shared.cache.removeAll()
    }

    /// Make even plain `LazyImage(url:)` calls use the authenticated loader.
    /// This keeps older mobile and shared views from silently bypassing the
    /// app's certificate and Jellyfin authentication policy.
    static func install() {
        ImagePipeline.shared = shared
    }

    /// Builds an authenticated request for artwork owned by a saved server.
    /// The token stays in the request header and never becomes part of the URL
    /// or Nuke's cache key.
    static func request(url: URL, serverID: String? = nil) -> ImageRequest {
        var urlRequest = URLRequest(url: url)
        if let serverID {
            // An explicitly scoped request must never fall back to the global
            // token if its server credential is missing. The private marker
            // tells the loader to fail closed; it is removed before transport.
            urlRequest.setValue("true", forHTTPHeaderField: scopedServerRequestHeader)
            if let credential = scopedCredential(for: url, serverID: serverID) {
                urlRequest.setValue(credential.token, forHTTPHeaderField: credential.header)
            }
        } else if let credential = credential(for: url) {
            urlRequest.setValue(credential.token, forHTTPHeaderField: credential.header)
        }
        return ImageRequest(urlRequest: urlRequest)
    }

    /// What the credential lookups read, decoded once: the saved servers,
    /// their tokens and the legacy `serverURL` mirror. Every image request
    /// used to JSON-decode the whole server list and ask the Keychain for a
    /// token (hundreds per Home scroll, #999). `credentialsChanged()` drops
    /// it; `SessionManager.saveServers` and every Keychain token write call
    /// that.
    private struct CredentialSnapshot {
        /// Nil: no list saved (a legacy single-server install).
        let servers: [ServerConfig]?
        /// A list is saved but doesn't decode.
        let undecodable: Bool
        let activeServerID: String?
        let legacyServerURL: URL?
        /// The token of the saved Jellyfin server the legacy `serverURL` /
        /// `userId` mirror describes: what that origin is sent. Taken from
        /// the mirror itself, not from `activeServerId`, which can name
        /// another server (an intent on the default server writes the mirror
        /// and leaves the app's last active server saved). The unscoped
        /// Keychain slot that used to supply it is gone (#1063).
        let mirroredJellyfinToken: String?
        /// Saved servers' tokens by server id.
        let tokens: [String: String]
        /// This install's device id, for the `Authorization` header.
        let deviceId: String?

        /// The header a Jellyfin token travels in: the client's own
        /// `Authorization: MediaBrowser … Token="…"`. Jellyfin 12 answers the
        /// legacy `X-Emby-Token` with 401 on authorized routes; every Jellyfin
        /// version the app supports accepts this form (all API calls use it).
        func jellyfin(_ token: String) -> (header: String, token: String) {
            ("Authorization", JellyfinClient.authorizationHeader(token: token, deviceId: deviceId))
        }
    }

    private static let snapshotLock = NSLock()
    /// Guarded by `snapshotLock`. Built outside the lock (it reads
    /// UserDefaults and the Keychain, never done under a lock) and stored
    /// only if no change came in meanwhile (`snapshotGeneration`).
    nonisolated(unsafe) private static var cachedSnapshot: CredentialSnapshot?
    nonisolated(unsafe) private static var snapshotGeneration = 0
    /// How many snapshots were built (tests).
    nonisolated(unsafe) private(set) static var snapshotBuilds = 0

    /// The saved servers, the active server or a token changed.
    static func credentialsChanged() {
        snapshotLock.withLock {
            snapshotGeneration += 1
            cachedSnapshot = nil
        }
    }

    /// Anything else that writes the server list or the legacy keys
    /// (a migration, a test) drops the snapshot too. Runs on the writing
    /// thread and only takes `snapshotLock` for an increment.
    private static let defaultsObserver: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: UserDefaults.didChangeNotification, object: nil, queue: nil
    ) { _ in SashimiImagePipeline.credentialsChanged() }

    /// The saved Jellyfin server the legacy mirror describes: same address
    /// and same user. Nil when none matches, or when the mirror has no user
    /// and more than one saved server shares the address.
    static func mirroredJellyfinServer(in servers: [ServerConfig], url: URL?, userID: String?) -> ServerConfig? {
        guard let url else { return nil }
        let atURL = servers.filter { $0.kind == .jellyfin && $0.url == url }
        if let userID { return atURL.first { $0.userId == userID } }
        return atURL.count == 1 ? atURL.first : nil
    }

    private static func snapshot() -> CredentialSnapshot {
        _ = defaultsObserver
        let (cached, generation) = snapshotLock.withLock { (cachedSnapshot, snapshotGeneration) }
        if let cached { return cached }
        let defaults = UserDefaults.standard
        let data = defaults.data(forKey: "servers")
        let decoded = data.flatMap { try? JSONDecoder().decode([ServerConfig].self, from: $0) }
        var tokens: [String: String] = [:]
        for server in decoded ?? [] {
            tokens[server.id] = KeychainHelper.get(forKey: "accessToken.\(server.id)")
        }
        let legacyServerURL = defaults.string(forKey: "serverURL").flatMap(URL.init(string:))
        let mirrored = mirroredJellyfinServer(
            in: decoded ?? [], url: legacyServerURL, userID: defaults.string(forKey: "userId")
        )
        let built = CredentialSnapshot(
            servers: data == nil ? nil : decoded,
            undecodable: data != nil && decoded == nil,
            activeServerID: defaults.string(forKey: "activeServerId"),
            legacyServerURL: legacyServerURL,
            mirroredJellyfinToken: mirrored.flatMap { tokens[$0.id] },
            tokens: tokens,
            deviceId: defaults.string(forKey: "deviceId")
        )
        snapshotLock.withLock {
            snapshotBuilds += 1
            if snapshotGeneration == generation { cachedSnapshot = built }
        }
        return built
    }

    /// Resolve credentials from the URL's saved server rather than from the
    /// mutable global active-server slot. This keeps plain `LazyImage(url:)`
    /// callers safe while a temporary detail scope points the shared client at
    /// another server.
    ///
    /// The header depends on the matched server's kind: Plex servers take
    /// `X-Plex-Token`, Jellyfin the client's `Authorization` header.
    ///
    /// A URL that identifies no saved server gets the mirrored Jellyfin
    /// server's token only when it is the legacy `serverURL` mirror's own origin, and never when
    /// it is a plex.tv / plex.direct host. If different servers match equally
    /// well (same origin and path depth) no credential is sent, because the
    /// choice would be a guess (see `preferredMatch`).
    fileprivate static func credential(for url: URL?) -> (header: String, token: String)? {
        let snapshot = snapshot()
        guard let url else { return snapshot.mirroredJellyfinToken.map(snapshot.jellyfin) }
        let servers = snapshot.servers ?? []

        var best: (depth: Int, servers: [ServerConfig]) = (-1, [])
        for server in servers {
            // Rank by the address that actually matched, not by server.url.
            let depths = serverURLs(of: server)
                .filter { serverURLMatches($0, requestURL: url) }
                .map { normalizedPath($0.path).count }
            guard let depth = depths.max() else { continue }
            if depth > best.depth {
                best = (depth, [server])
            } else if depth == best.depth {
                best.servers.append(server)
            }
        }

        if let match = preferredMatch(among: best.servers, activeID: snapshot.activeServerID) {
            // Once the URL identifies a saved server, fail closed if that
            // server's scoped credential is unavailable.
            return snapshot.tokens[match.id].map {
                match.kind == .plex ? ("X-Plex-Token", $0) : snapshot.jellyfin($0)
            }
        }
        return legacyCredential(for: url, snapshot: snapshot)
    }

    /// One saved server among equally good matches, or nil when the choice
    /// would be a guess. The same Jellyfin server saved for two users (or the
    /// same Plex server saved twice) is not a guess: any of them reaches it, so
    /// the active one wins, else the first saved, as before Plex support.
    /// Different kinds, or different Plex machines, send nothing.
    private static func preferredMatch(among tied: [ServerConfig], activeID: String?) -> ServerConfig? {
        guard let first = tied.first else { return nil }
        let sameServer = tied.allSatisfy {
            $0.kind == first.kind && $0.plex?.machineIdentifier == first.plex?.machineIdentifier
        }
        guard sameServer else { return nil }
        return tied.first { $0.id == activeID } ?? first
    }

    private static func legacyCredential(for url: URL, snapshot: CredentialSnapshot) -> (header: String, token: String)? {
        guard let host = url.host?.lowercased(),
              !isPlexHost(host),
              let legacy = snapshot.legacyServerURL,
              legacy.scheme?.lowercased() == url.scheme?.lowercased(),
              legacy.host?.lowercased() == host,
              effectivePort(for: legacy) == effectivePort(for: url),
              let token = snapshot.mirroredJellyfinToken else { return nil }
        return snapshot.jellyfin(token)
    }

    private static func isPlexHost(_ host: String) -> Bool {
        ["plex.tv", "plex.direct"].contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    /// The scoped server's credential, only when `url` is on one of that
    /// server's own origins. Plex metadata links to absolute URLs on other
    /// hosts (person thumbs on plex.tv's CDN), and the server token must
    /// never travel there; those load uncredentialed. Jellyfin artwork URLs
    /// are built from the server's own address, so they always match.
    ///
    /// A server id missing from the saved list (no list yet: a legacy
    /// single-server install; or a list that decodes without it:
    /// mid-migration) keeps the behaviour from before Plex support: its token
    /// as a Jellyfin credential. Only Jellyfin predates the list, and a removed
    /// server's token is deleted with it. A list that exists but won't decode
    /// says nothing about the id's kind, so it sends nothing, and the fallback
    /// never goes to a plex.tv or plex.direct host.
    private static func scopedCredential(for url: URL, serverID: String) -> (header: String, token: String)? {
        let snapshot = snapshot()
        guard !snapshot.undecodable else { return nil }
        guard let server = snapshot.servers?.first(where: { $0.id == serverID }) else {
            // Not in the list (or no list): the rare legacy path, read directly.
            guard let host = url.host?.lowercased(), !isPlexHost(host),
                  let token = KeychainHelper.get(forKey: "accessToken.\(serverID)") else { return nil }
            return snapshot.jellyfin(token)
        }
        guard let token = snapshot.tokens[serverID],
              serverURLs(of: server).contains(where: { sameOrigin($0, url) }) else { return nil }
        return server.kind == .plex ? ("X-Plex-Token", token) : snapshot.jellyfin(token)
    }

    private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased()
            && effectivePort(for: lhs) == effectivePort(for: rhs)
    }

    /// A Plex server is reachable at several addresses (local, plex.direct,
    /// relay), and its image requests may use any it has resolved, including
    /// the live address a `PlexClient` was repointed to.
    private static func serverURLs(of server: ServerConfig) -> [URL] {
        guard server.kind == .plex, let plex = server.plex else { return [server.url] }
        return [server.url] + (plex.lastGoodURI.map { [$0] } ?? [])
            + PlexConnectionPicker.eligible(plex.connections).map(\.uri)
            + (PlexLiveAddresses.url(for: server.id).map { [$0] } ?? [])
    }

    private static func serverURLMatches(_ savedURL: URL, requestURL: URL) -> Bool {
        guard savedURL.scheme?.lowercased() == requestURL.scheme?.lowercased(),
              savedURL.host?.lowercased() == requestURL.host?.lowercased(),
              effectivePort(for: savedURL) == effectivePort(for: requestURL) else {
            return false
        }

        let basePath = normalizedPath(savedURL.path)
        let requestPath = normalizedPath(requestURL.path)
        return basePath.isEmpty
            || requestPath == basePath
            || requestPath.hasPrefix("\(basePath)/")
    }

    private static func normalizedPath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmed.isEmpty ? "" : "/\(trimmed)"
    }

    private static func effectivePort(for url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    /// Sized for a 4K-capable but memory-constrained Apple TV. The default is a
    /// share of physical RAM, which is generous on a phone and reckless on a box
    /// that also has to hold a decoded 1920-wide backdrop and a video pipeline.
    static func configureCaches() {
        #if os(tvOS)
        ImageCache.shared.costLimit = 96 * 1024 * 1024
        #else
        ImageCache.shared.costLimit = 128 * 1024 * 1024
        #endif
        ImageCache.shared.countLimit = 300
    }
}

/// One-time image cache reset, guarded by a stored version number.
///
/// The disk cache is keyed by URL. Until image URLs carried Jellyfin's `tag`
/// query parameter, a picture replaced on the server (e.g. re-fetched in
/// higher resolution) kept its URL, so devices showed the old cached copy
/// forever. Tagged URLs fix that going forward, but untagged entries already
/// on disk would still be served wherever a tag is unknown, so the cache is
/// cleared once. Bump `currentVersion` to force another clear in a future
/// release.
enum ImageCacheReset {
    static let currentVersion = 1
    static let defaultsKey = "imageCacheVersion"

    /// Runs `clear` and records `currentVersion` if the stored version is
    /// older (absent counts as 0). Returns whether it cleared.
    @discardableResult
    static func runIfNeeded(defaults: UserDefaults = .standard, clear: () -> Void) -> Bool {
        guard defaults.integer(forKey: defaultsKey) < currentVersion else { return false }
        clear()
        defaults.set(currentVersion, forKey: defaultsKey)
        return true
    }
}
