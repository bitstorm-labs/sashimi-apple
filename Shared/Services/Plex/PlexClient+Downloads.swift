import Foundation
import os

/// Why a title on a Plex server can't be downloaded, as the viewer reads it.
/// Not known for sure counts as no.
enum PlexDownloadRefusal: LocalizedError, Equatable {
    /// The server's owner has downloads off for this library.
    case ownerForbids
    case needsPlexPass
    case unclear
    /// A film cut into parts: one of them alone isn't the film.
    case severalFiles
    case sentElsewhere
    /// The server has no https address: a download that starts later could go
    /// out over another network than the one it was asked for on.
    case notSecure

    var errorDescription: String? {
        switch self {
        case .ownerForbids: String(localized: "The server's owner doesn't allow downloads from this library.")
        case .needsPlexPass: String(localized: "Downloading from Plex needs a Plex Pass.")
        case .unclear: String(localized: "This Plex server didn't say whether downloads are allowed.")
        case .severalFiles: String(localized: "This title is split over several files, so it can't be downloaded.")
        case .sentElsewhere: String(localized: "This Plex server sends its files from another address, so they can't be downloaded.")
        case .notSecure: String(localized: "This Plex server has no secure connection, and downloads need one.")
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
    /// The subtitle inside the file that the viewer has chosen on the server,
    /// if it is text.
    let chosenSubtitle: MediaStream?
}

/// A subtitle inside a video that a download can take along.
struct DownloadSubtitleChoice: Identifiable, Hashable, Sendable {
    let sourceID: String
    let index: Int
    let title: String

    var id: Int { index }
}

/// What downloads ask of a Plex server (#1221).
extension PlexClient {
    /// The title's first file, once both permissions are there: the owner's,
    /// for the title's library, and the viewer's own Plex Pass. Throws a
    /// `PlexDownloadRefusal` otherwise, and a `PlexError` when nobody answered.
    ///
    /// Only the library's own `allowSync` counts: the list around the
    /// libraries, and titles, say other things under the same name.
    func downloadable(
        _ itemID: String,
        libraries: @Sendable () async throws -> [PlexDirectory],
        plexPass: @Sendable () async throws -> PlexPass
    ) async throws -> PlexDownloadable {
        let (metadata, container) = try await metadata(itemID)
        guard let library = metadata.librarySectionID ?? container.librarySectionID else { throw PlexDownloadRefusal.unclear }
        guard let allowed = try await libraries().first(where: { $0.key == String(library) })?.allowSync else {
            throw PlexDownloadRefusal.unclear
        }
        guard allowed else { throw PlexDownloadRefusal.ownerForbids }
        switch try await plexPass() {
        case .active: break
        case .none: throw PlexDownloadRefusal.needsPlexPass
        case .unknown: throw PlexDownloadRefusal.unclear
        }
        // Any version cut into parts counts: which one the server would take
        // isn't known.
        guard !(metadata.media ?? []).contains(where: { ($0.parts?.count ?? 0) > 1 }) else { throw PlexDownloadRefusal.severalFiles }
        guard let source = PlexTranslator.mediaSources(metadata).first, let path = partCache[source.id]?.key else {
            throw PlexError.httpStatus(404)
        }
        let chosen = metadata.media?.first?.parts?.first?.streams?
            .first { $0.streamType == 3 && $0.selected == true && $0.key == nil }
            .map(PlexTranslator.stream)
        return PlexDownloadable(source: source, filePath: path, chosenSubtitle: chosen.flatMap { Self.burnsIn($0) ? nil : $0 })
    }

    /// The text subtitles inside the file, to choose one from: the server puts
    /// only a chosen one into a download. None if the viewer has chosen a text
    /// subtitle already.
    func subtitlesToChoose(_ itemID: String) async throws -> [DownloadSubtitleChoice] {
        let metadata = try await metadata(itemID).0
        let texts = (metadata.media?.first?.parts?.first?.streams ?? []).filter { $0.streamType == 3 && !Self.burnsIn(PlexTranslator.stream($0)) }
        guard let source = PlexTranslator.mediaSources(metadata).first, !texts.contains(where: { $0.selected == true }) else { return [] }
        return texts.filter { $0.key == nil }.map(PlexTranslator.stream).compactMap { stream in
            stream.index.map {
                DownloadSubtitleChoice(sourceID: source.id, index: $0, title: stream.displayTitle ?? stream.language ?? "")
            }
        }
    }

    func libraries() async throws -> [PlexDirectory] {
        try await fetch("/library/sections").directories ?? []
    }

    /// Whether a Plex server is what answers at its address.
    func isThere() async -> Bool {
        (try? await fetch("/identity"))?.machineIdentifier != nil
    }

    /// Whether the server answers for a file itself, or on the same host after
    /// a redirect, without another address in between. Only its first byte is
    /// asked for.
    func answersItself(_ request: URLRequest) async throws -> Bool {
        var request = request
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let redirects = SameServerRedirects()
        do {
            let (bytes, _) = try await session.bytes(for: request, delegate: redirects)
            bytes.task.cancel()
        } catch where !redirects.leftServer {
            throw PlexError.network
        } catch {}
        return !redirects.leftServer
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

    struct DownloadTimelineParts {
        let chapters: [ChapterInfo]
        var layout: TrickplayInfo?
        var index: URLRequest?
    }

    /// The chapters of a title and, if its first file has pictures, the
    /// request for all of them in one file: a film's are hundreds.
    func downloadTimeline(_ itemID: String) async throws -> DownloadTimelineParts {
        let metadata = try await metadata(itemID).0
        let chapters = PlexTranslator.chapters(metadata) ?? []
        guard let part = PlexTranslator.mediaSources(metadata).first.flatMap({ Int($0.id) }),
              let layout = PlexTranslator.scrubbingPictures(metadata)?[String(part)]?.values.first,
              let url = url("/library/parts/\(part)/indexes/sd") else { return DownloadTimelineParts(chapters: chapters) }
        return DownloadTimelineParts(chapters: chapters, layout: layout, index: authorizedRequest(url))
    }

    /// What the server knows about these titles, each with its watched state.
    func items(_ ids: [String]) async throws -> [BaseItemDto] {
        guard !ids.isEmpty else { return [] }
        return (try await fetch(try metadataPath(ids.joined(separator: ","))).metadata ?? []).map { PlexTranslator.item($0, libraryName: nil) }
    }

    /// Whether this is the address a download's video is asked for at.
    static func isDownload(_ url: URL?) -> Bool {
        isPreparedVideo(url) || url?.path.contains("/library/parts/") == true
    }

    /// The file itself, as it is on the server.
    func fileRequest(_ path: String) -> URLRequest? {
        guard path.hasPrefix("/") else { return nil }
        return url(path, query: [URLQueryItem(name: "download", value: "1")]).map { authorizedRequest($0) }
    }
}

/// Follows a redirect only on the server it started on, and remembers one that
/// would have left it.
private final class SameServerRedirects: NSObject, URLSessionTaskDelegate {
    private let left = OSAllocatedUnfairLock(initialState: false)
    var leftServer: Bool { left.withLock { $0 } }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let stays = CredentialRedirectPolicy.keepsCredential(from: task.originalRequest?.url, to: request.url)
        if !stays { left.withLock { $0 = true } }
        completionHandler(stays ? request : nil)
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
