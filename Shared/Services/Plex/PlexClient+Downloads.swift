import Foundation

/// Why a title on a Plex server can't be downloaded, as the viewer reads it.
/// Not known for sure counts as no.
enum PlexDownloadRefusal: LocalizedError, Equatable {
    /// The server's owner has downloads off for this library.
    case ownerForbids
    case needsPlexPass
    case unclear

    var errorDescription: String? {
        switch self {
        case .ownerForbids: String(localized: "The server's owner doesn't allow downloads from this library.")
        case .needsPlexPass: String(localized: "Downloading from Plex needs a Plex Pass.")
        case .unclear: String(localized: "This Plex server didn't say whether downloads are allowed.")
        }
    }
}

/// Whether the viewer's own account has a Plex Pass.
enum PlexPass { case active, none, unknown }

/// A title the viewer may download, and the file an Original one is.
struct PlexDownloadable: Sendable {
    let source: MediaSourceInfo
    /// `/library/parts/{id}/{changedAt}/file.{ext}`.
    let filePath: String
}

/// What downloads ask of a Plex server (#1221).
extension PlexClient {
    /// The title's first file, once both permissions are there: the owner's,
    /// for the title's library, and the viewer's own Plex Pass. Throws a
    /// `PlexDownloadRefusal` otherwise, and a `PlexError` when nobody answered.
    ///
    /// Only the library's own `allowSync` counts: the list around the
    /// libraries, and titles, say other things under the same name.
    func downloadable(_ itemID: String, plexPass: @Sendable () async throws -> PlexPass) async throws -> PlexDownloadable {
        let (metadata, container) = try await metadata(itemID)
        guard let library = metadata.librarySectionID ?? container.librarySectionID else { throw PlexDownloadRefusal.unclear }
        let libraries = try await fetch("/library/sections").directories ?? []
        guard let allowed = libraries.first(where: { $0.key == String(library) })?.allowSync else {
            throw PlexDownloadRefusal.unclear
        }
        guard allowed else { throw PlexDownloadRefusal.ownerForbids }
        switch try await plexPass() {
        case .active: break
        case .none: throw PlexDownloadRefusal.needsPlexPass
        case .unknown: throw PlexDownloadRefusal.unclear
        }
        guard let source = PlexTranslator.mediaSources(metadata).first, let path = partCache[source.id]?.key else {
            throw PlexError.httpStatus(404)
        }
        return PlexDownloadable(source: source, filePath: path)
    }

    /// The title's files, each with the subtitles that can be fetched beside it.
    func downloadSources(_ itemID: String) async throws -> [MediaSourceInfo] {
        PlexTranslator.mediaSources(try await metadata(itemID).0).map { source in
            MediaSourceInfo(
                id: source.id, path: nil, container: source.container, supportsDirectPlay: nil, supportsDirectStream: nil,
                supportsTranscoding: nil, transcodingUrl: nil,
                mediaStreams: source.mediaStreams?.filter { $0.type != "Subtitle" || ($0.isExternal == true && !Self.burnsIn($0)) },
                bitrate: source.bitrate, defaultAudioStreamIndex: source.defaultAudioStreamIndex
            )
        }
    }

    /// What the server knows about these titles, each with its watched state.
    func items(_ ids: [String]) async throws -> [BaseItemDto] {
        guard !ids.isEmpty else { return [] }
        return (try await fetch(try metadataPath(ids.joined(separator: ","))).metadata ?? []).map { PlexTranslator.item($0, libraryName: nil) }
    }

    /// The file itself, as it is on the server.
    func fileRequest(_ path: String) -> URLRequest? {
        guard path.hasPrefix("/") else { return nil }
        return url(path, query: [URLQueryItem(name: "download", value: "1")]).map { authorizedRequest($0) }
    }
}

extension PlexPass {
    /// The viewer's, from the Plex account signed in on this device. Another
    /// account's says nothing about them.
    @MainActor
    static func ofViewer(_ accountUUID: String, account: any PlexAccountProviding = PlexAccountStore.shared) async throws -> PlexPass {
        guard let token = account.token() else { throw PlexError.notSignedIn }
        guard account.account?.uuid == accountUUID else { return .unknown }
        do {
            return try await PlexTVClient(accountToken: token).plexPass()
        } catch PlexError.unauthorized {
            // The account's sign-in, not the server's.
            throw PlexError.notSignedIn
        }
    }
}

extension PlexTVClient {
    func plexPass() async throws -> PlexPass {
        guard let isActive = try await userDetails().subscriptionIsActive else { return .unknown }
        return isActive ? .active : .none
    }
}
