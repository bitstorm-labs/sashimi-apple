import Foundation

/// Downloads from a Plex server (#1221). The video is only asked for once the
/// server's owner and the viewer's Plex Pass both allow it.
struct PlexDownloadSource: DownloadSource {
    let client: PlexClient
    let plexPass: @Sendable () async throws -> PlexPass

    func video(itemID: String, quality: DownloadQuality) -> DownloadVideo {
        .afterAsking { [client, plexPass] in
            let title = try await client.downloadable(itemID, plexPass: plexPass)
            // The file as it is, so it has to open here as it is.
            guard quality == .original, DeviceMediaCompatibility.canDirectPlayOnDevice(title.source),
                  let request = await client.fileRequest(title.filePath) else { throw PlexError.unsupported }
            return DownloadVideoAnswer(request: request, source: title.source)
        }
    }

    func artworkRequest(_ artwork: DownloadPicture, itemID: String) -> URLRequest? {
        let url = switch artwork {
        case .poster: client.syncImageURL(itemId: itemID, imageType: "Primary", maxWidth: 400, tag: nil, serverURL: nil)
        case .backdrop: client.syncImageURL(itemId: itemID, imageType: "Backdrop", maxWidth: 1280, tag: nil, serverURL: nil)
        }
        return url.map {
            var request = URLRequest(url: $0)
            for (field, value) in PlexHTTP.headers(token: client.token, defaults: .standard) where field != "Accept" {
                request.setValue(value, forHTTPHeaderField: field)
            }
            return request
        }
    }

    func subtitleRequest(itemID: String, streamIndex: Int) async -> URLRequest? {
        await client.subtitleRequest(itemId: itemID, mediaSourceId: nil, subtitleIndex: streamIndex)
    }

    /// Only the subtitles that are files of their own: the server gives out no
    /// others.
    func playbackInfo(itemID: String, itemType: ItemType?) async throws -> PlaybackInfoResponse {
        PlaybackInfoResponse(mediaSources: try await client.downloadSources(itemID), playSessionId: nil)
    }

    func item(_ itemID: String) async throws -> BaseItemDto {
        try await client.getItem(itemId: itemID)
    }

    func token(sentIn request: URLRequest?) -> DownloadSentToken {
        guard let sent = request?.value(forHTTPHeaderField: "X-Plex-Token") else { return .unknown }
        return sent == client.token ? .current : .replaced
    }

    func checkToken() async -> DownloadTokenCheck {
        do {
            _ = try await client.fetch("/library/sections")
            return .accepted
        } catch PlexError.unauthorized {
            return .refused
        } catch {
            return .unknown
        }
    }
}
