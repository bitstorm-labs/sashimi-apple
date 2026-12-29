import Foundation

/// What a download asks its server for, one implementation per kind of server
/// (#1221). `DownloadManager` owns the queue, the network rules and the files;
/// it takes every request from here and applies "Download over Cellular"
/// itself, so a source sets nothing of the sort.
///
/// Made for one server with the token saved at that moment, for one round of
/// questions: what holds for all of a server's titles is asked once. The requests carry
/// that token in a header, never in the address. Calls that ask the server
/// something (`playbackInfo`, `item`, `checkToken`) need a source made just
/// then: they share the server's client, which an older token would replace.
protocol DownloadSource: Sendable {
    /// Whether the server decides about a download before it starts.
    var asksFirst: Bool { get }
    var token: String { get }
    func video(itemID: String, quality: DownloadQuality) -> DownloadVideo
    func artworkRequest(_ artwork: DownloadPicture, itemID: String) -> URLRequest?
    /// One subtitle track as a file the player can read offline; nil if there
    /// is none to fetch. Throws when that couldn't be found out.
    func subtitleRequest(itemID: String, streamIndex: Int) async throws -> URLRequest?
    /// The title's media sources, as offline playback would use them.
    func playbackInfo(itemID: String, itemType: ItemType?) async throws -> PlaybackInfoResponse
    func item(_ itemID: String) async throws -> BaseItemDto
    /// The title's chapters and scrubbing pictures, for the file a download
    /// is made from.
    func timeline(itemID: String) async throws -> DownloadTimelineOffer

    /// Which token a request made by a source of this kind carries. Asked
    /// about a download the server refused, perhaps queued by an older version.
    func token(sentIn request: URLRequest?) -> DownloadSentToken
    /// Whether the server still accepts the token at all.
    func checkToken() async -> DownloadTokenCheck
}

enum DownloadVideo {
    /// Its request, known without asking anybody; nil if no address can be
    /// made of it.
    case request(URLRequest?)
    /// The server decides first, whatever the quality, and each time the
    /// download starts over.
    case afterAsking(@Sendable () async throws -> DownloadVideoAnswer)
}

struct DownloadVideoAnswer: Sendable {
    /// A yes counts this long, from when the question was sent: one that is
    /// older is asked for again before the download is handed to iOS, which
    /// may still start it later.
    static let lifetime: TimeInterval = 5 * 60

    let request: URLRequest
    /// What it is made from, for the size estimate.
    let source: MediaSourceInfo
    /// What it really is: Original can turn out not to play here.
    let quality: DownloadQuality
    /// When the oldest of the permissions behind it was asked for.
    let askedAt: Date
}

/// The time an answer's age is measured by.
enum DownloadClock {
    #if DEBUG
    /// Tests only: how much later it is than it is.
    nonisolated(unsafe) static var aheadForTesting: TimeInterval = 0
    static var now: Date { Date().addingTimeInterval(aheadForTesting) }
    #else
    static var now: Date { Date() }
    #endif
}

enum DownloadPicture {
    case poster, backdrop
}

enum DownloadSentToken {
    /// The one this source has.
    case current
    /// Another one, replaced by a newer sign-in.
    case replaced
    /// The request says nothing: iOS may hand a task back without its headers.
    case unknown
}

enum DownloadTokenCheck { case accepted, refused, unknown }

struct JellyfinDownloadSource: DownloadSource {
    #if DEBUG
    /// Tests only: how many video requests were made.
    nonisolated(unsafe) static var videosForTesting = 0
    #endif

    let asksFirst = false
    let server: ServerConfig
    let token: String

    private var client: JellyfinClient {
        ScopedJellyfinClients.client(
            serverID: server.id, url: server.url, token: token, userId: server.userId, deviceId: server.sentDeviceId
        )
    }

    func video(itemID: String, quality: DownloadQuality) -> DownloadVideo {
        #if DEBUG
        Self.videosForTesting += 1
        #endif
        return .request(request(DownloadURLBuilder.downloadURL(
            itemId: itemID, quality: quality, serverURL: server.url, deviceId: server.sentDeviceId
        )))
    }

    func artworkRequest(_ artwork: DownloadPicture, itemID: String) -> URLRequest? {
        switch artwork {
        case .poster: request(DownloadURLBuilder.posterURL(itemId: itemID, serverURL: server.url))
        case .backdrop: request(DownloadURLBuilder.backdropURL(itemId: itemID, serverURL: server.url))
        }
    }

    func subtitleRequest(itemID: String, streamIndex: Int) -> URLRequest? {
        request(DownloadURLBuilder.subtitleURL(itemId: itemID, subtitleIndex: streamIndex, serverURL: server.url))
    }

    func playbackInfo(itemID: String, itemType: ItemType?) async throws -> PlaybackInfoResponse {
        // Downloads always use the AVPlayer profile: offline playback is
        // AVPlayer, which can't open an MKV that an mpv profile would let
        // the server hand over untouched.
        try await client.getPlaybackInfo(itemId: itemID, itemType: itemType, engine: .avFoundation)
    }

    func item(_ itemID: String) async throws -> BaseItemDto {
        try await client.getItem(itemId: itemID)
    }

    func timeline(itemID: String) async throws -> DownloadTimelineOffer {
        let item = try await client.getItem(itemId: itemID)
        var offer = DownloadTimelineOffer(chapters: item.chapters ?? [])
        // The size the player asks for online. The title's own id is that of
        // its first file.
        guard let layout = TrickplayChoice.info(for: item, mediaSourceId: nil),
              let sheets = DownloadTimeline.sheetCount(layout) else { return offer }
        var requests: [URLRequest] = []
        for sheet in 0..<sheets {
            guard let request = await client.trickplayTileRequest(
                itemId: itemID, mediaSourceId: item.id, width: layout.width, sheetIndex: sheet) else { return offer }
            requests.append(request)
        }
        offer.layout = layout
        offer.pictures = .sheets(requests)
        return offer
    }

    func token(sentIn request: URLRequest?) -> DownloadSentToken {
        guard let sent = request?.value(forHTTPHeaderField: "Authorization") else { return .unknown }
        return sent == DownloadURLBuilder.authorizationHeader(accessToken: token) ? .current : .replaced
    }

    func checkToken() async -> DownloadTokenCheck {
        do {
            _ = try await client.getUser(userId: server.userId)
            return .accepted
        } catch JellyfinError.sessionExpired {
            return .refused
        } catch {
            return .unknown
        }
    }

    private func request(_ url: URL?) -> URLRequest? {
        url.flatMap { DownloadURLBuilder.authorizedRequest(for: $0, accessToken: token) }
    }
}
