import Foundation
import Nuke
import os

private let scopedServerRequestHeader = "X-Sashimi-Scoped-Server"

/// Adds the server's token to picture requests without putting it in the URL
/// (`SashimiImagePipeline.authorized`). Jellyfin protects image endpoints just
/// like its JSON API, while Nuke's default loader only knows about the URL and
/// therefore sent these requests unauthenticated.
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
        loader.loadData(
            with: SashimiImagePipeline.authorized(request),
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

    static let shared = makePipeline(dataCache: try? DataCache(name: "com.mondominator.sashimi.images"))

    /// `protocolClasses`: tests only, to see what goes out.
    static func makePipeline(dataCache: (any DataCaching)?, protocolClasses: [AnyClass] = []) -> ImagePipeline {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = true
        // Nuke owns caching (memory + its own disk cache), so URLCache would
        // only duplicate bytes on disk.
        configuration.urlCache = nil
        configuration.protocolClasses = protocolClasses + (configuration.protocolClasses ?? [])

        let dataLoader = JellyfinImageDataLoader(
            configuration: configuration,
            delegate: sessionDelegate
        )

        return ImagePipeline {
            $0.dataLoader = dataLoader
            $0.dataCache = dataCache
            $0.imageCache = ImageCache.shared
            // Artwork is immutable for a given item+tag, and Jellyfin serves it
            // without useful cache headers, so honouring the response would mean
            // re-fetching constantly.
            $0.dataCachePolicy = .storeAll
        }
    }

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

    /// A request for a picture whose whole address an answer gave: Seerr's and
    /// the Watchlist's pictures. It never has a
    /// sign-in, wherever the address leads. (Seerr can give a Jellyfin
    /// person's picture; Jellyfin sends those to anyone.)
    static func request(withoutSignIn url: URL) -> ImageRequest {
        ImageRequest(urlRequest: withNoSignIn(url))
    }

    /// The same for a `WebPicture`, whose redirects have to lead to one too.
    static func request(webPicture url: URL) -> ImageRequest {
        ImageRequest(urlRequest: WebPicture.marked(withNoSignIn(url)))
    }

    /// Marked as scoped, with no server's sign-in: the loader adds none.
    private static func withNoSignIn(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("true", forHTTPHeaderField: scopedServerRequestHeader)
        return request
    }

    /// Whether `url` is on the host of a saved server, at any of its addresses.
    static func isOnSavedServer(_ url: URL) -> Bool {
        func host(_ url: URL) -> String? {
            url.host.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        }
        return (snapshot().servers ?? []).flatMap(serverURLs).contains { host($0) == host(url) }
    }

    /// `request` as the loader sends it. The sign-in goes with GETs for
    /// pictures at the addresses the app makes (`PictureAddress`): one that
    /// carries it already (a scrub picture) keeps it, one scoped to a server
    /// has only that server's, and any other gets that of the saved server its
    /// address belongs to.
    static func authorized(_ request: URLRequest) -> URLRequest {
        guard request.httpMethod == "GET", let url = request.url, PictureAddress(url) != nil else {
            var plain = CredentialRedirectPolicy.withoutCredentials(request)
            plain.setValue(nil, forHTTPHeaderField: scopedServerRequestHeader)
            return plain
        }
        var authorized = request
        authorized.setValue(nil, forHTTPHeaderField: scopedServerRequestHeader)
        if request.value(forHTTPHeaderField: scopedServerRequestHeader) != "true",
           CredentialRedirectPolicy.credentialHeaders.allSatisfy({ request.value(forHTTPHeaderField: $0) == nil }),
           let credential = credential(for: url) {
            authorized.setValue(credential.token, forHTTPHeaderField: credential.header)
        }
        return authorized
    }

    /// What the credential lookups read, decoded once: the saved servers and
    /// their tokens. Every image request used to JSON-decode the whole server
    /// list and ask the Keychain for a token (hundreds per Home scroll, #999). `credentialsChanged()` drops
    /// it; `SessionManager.saveServers` and every Keychain token write call
    /// that.
    private struct CredentialSnapshot {
        /// Nil: no list saved (a legacy single-server install).
        let servers: [ServerConfig]?
        /// A list is saved but doesn't decode.
        let undecodable: Bool
        let activeServerID: String?
        /// Saved servers' credentials by server id; none without a token.
        let credentials: [String: Credential]
    }

    private typealias Credential = (header: String, token: String)

    /// The header a Jellyfin token travels in: the client's own
    /// `Authorization: MediaBrowser … Token="…"`. Jellyfin 12 answers the
    /// legacy `X-Emby-Token` with 401 on authorized routes; every Jellyfin
    /// version the app supports accepts this form (all API calls use it).
    private static func jellyfinCredential(_ token: String, serverID: String) -> Credential {
        ("Authorization", JellyfinClient.authorizationHeader(token: token, deviceId: ServerDeviceID.sent(to: serverID)))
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

    private static func snapshot() -> CredentialSnapshot {
        _ = defaultsObserver
        let (cached, generation) = snapshotLock.withLock { (cachedSnapshot, snapshotGeneration) }
        if let cached { return cached }
        let defaults = UserDefaults.standard
        let data = defaults.data(forKey: "servers")
        let decoded = data.flatMap { try? JSONDecoder().decode([ServerConfig].self, from: $0) }
        var credentials: [String: Credential] = [:]
        for server in decoded ?? [] {
            guard let token = ServerToken.get(for: server) else { continue }
            credentials[server.id] = server.kind == .plex
                ? ("X-Plex-Token", token) : jellyfinCredential(token, serverID: server.id)
        }
        let built = CredentialSnapshot(
            servers: data == nil ? nil : decoded,
            undecodable: data != nil && decoded == nil,
            activeServerID: defaults.string(forKey: "activeServerId"),
            credentials: credentials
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
    /// Only for a picture's address (`PictureAddress`) under one of the
    /// server's own. The header depends on the matched server's kind: Plex
    /// servers take `X-Plex-Token`, Jellyfin the client's `Authorization`
    /// header. If different servers match no credential is sent, because the
    /// choice would be a guess (see `preferredMatch`), nor when the matched
    /// server has none.
    private static func credential(for url: URL) -> Credential? {
        guard let picture = PictureAddress(url) else { return nil }
        let snapshot = snapshot()
        let matches = (snapshot.servers ?? []).filter { isPicture(picture, at: url, of: $0) }
        return preferredMatch(among: matches, activeID: snapshot.activeServerID).flatMap { snapshot.credentials[$0.id] }
    }

    private static func isPicture(_ picture: PictureAddress, at url: URL, of server: ServerConfig) -> Bool {
        picture.kind == server.kind && serverURLs(of: server).contains { sameOrigin($0, url) && picture.isUnder($0) }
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

    private static func isPlexHost(_ host: String) -> Bool {
        ["plex.tv", "plex.direct"].contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    /// The scoped server's credential, only when `url` is a picture's address
    /// (`PictureAddress`) under one of that server's own. Plex metadata links
    /// to absolute URLs on other hosts (person thumbs on plex.tv's CDN), and the server token must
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
    private static func scopedCredential(for url: URL, serverID: String) -> Credential? {
        guard let picture = PictureAddress(url) else { return nil }
        let snapshot = snapshot()
        guard !snapshot.undecodable else { return nil }
        guard let server = snapshot.servers?.first(where: { $0.id == serverID }) else {
            // Not in the list (or no list): the rare legacy path, read directly.
            guard picture.kind == .jellyfin, let host = url.host?.lowercased(), !isPlexHost(host),
                  let token = ServerToken.get(unlistedID: serverID, for: url) else { return nil }
            return jellyfinCredential(token, serverID: serverID)
        }
        guard isPicture(picture, at: url, of: server) else { return nil }
        return snapshot.credentials[serverID]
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

extension MediaServerClient {
    /// The request for a cast member's picture. On a Plex server its whole
    /// address comes with the title, so it goes without a sign-in.
    func personImageRequest(_ person: PersonInfo, maxWidth: Int, serverURL: URL?, serverID: String?) -> ImageRequest? {
        guard let tag = person.primaryImageTag,
              let url = personImageURL(personId: person.id, maxWidth: maxWidth, tag: tag, serverURL: serverURL) else { return nil }
        return kind == .plex
            ? SashimiImagePipeline.request(webPicture: url) : SashimiImagePipeline.request(url: url, serverID: serverID)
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
