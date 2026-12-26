import Foundation

/// One title in a Plex server's own download queue, where the server puts a
/// video in a form this device can play before it is fetched.
struct PlexDownloadEntry: Codable, Equatable, Sendable {
    let queue: Int
    let item: Int
}

enum PlexDownloadState: Equatable { case preparing, ready, gone }

/// How large the server may make a video; without one it keeps the quality.
struct PlexDownloadLimits: Sendable {
    let bitsPerSecond: Int
    let width: Int
}

/// The server's download queue (#1221): one per device and account, emptied by
/// the app as the videos come in.
extension PlexClient {
    private struct Queue: Decodable { let id: Int }
    private struct Added: Decodable { let id: Int }
    private struct Item: Decodable { let status: String? }

    private struct QueueContainer: Decodable {
        let queues: [Queue]?
        let added: [Added]?
        let items: [Item]?

        private enum CodingKeys: String, CodingKey {
            case queues = "DownloadQueue"
            case added = "AddedQueueItems"
            case items = "DownloadQueueItem"
        }
    }

    private static let queuePath = "/downloadQueue"

    /// An MP4 for Apple's player: video and audio it can play are copied, the
    /// rest is converted, and a text subtitle becomes a track of its own. HEVC
    /// only where it is copied: the server would otherwise convert to it.
    static func downloadProfile(keepsQuality: Bool) -> String {
        "add-transcode-target(type=videoProfile&context=static&protocol=http&container=mp4"
            + "&videoCodec=\(keepsQuality ? "h264,hevc" : "h264")&audioCodec=aac,ac3,eac3&subtitleCodec=mov_text&replace=true)"
    }

    /// Has the server prepare a title. `withSubtitle`: the text track the
    /// viewer has chosen comes along inside. Only asked for when there is one:
    /// another kind could end up in the picture.
    func addDownload(_ itemID: String, limits: PlexDownloadLimits?, withSubtitle: Bool) async throws -> PlexDownloadEntry {
        guard let queue = try await downloadQueue(Self.queuePath, method: "POST").queues?.first?.id else { throw PlexError.decoding }
        var query = [
            ("keys", try metadataPath(itemID)), ("directPlay", "0"), ("directStream", "1"), ("directStreamAudio", "1"),
            ("protocol", "http"), ("hasMDE", "1"), ("mediaIndex", "0"), ("partIndex", "0"),
            ("subtitles", withSubtitle ? "embedded" : "none"),
            ("location", Self.isLocalAddress(baseURL) ? "lan" : "wan")
        ]
        if let limits {
            query.append(("videoBitrate", String(limits.bitsPerSecond / 1000)))
            if let resolution = Self.videoResolution(forMaxWidth: limits.width) { query.append(("videoResolution", resolution)) }
        }
        let added = try await downloadQueue(Self.queuePath + "/\(queue)/add", query: query, method: "POST", headers: [
            "X-Plex-Platform": "Generic",
            "X-Plex-Client-Profile-Name": "Generic",
            "X-Plex-Client-Profile-Extra": Self.downloadProfile(keepsQuality: limits == nil)
        ])
        guard let item = added.added?.first?.id else { throw PlexError.decoding }
        return PlexDownloadEntry(queue: queue, item: item)
    }

    /// `.gone`: the server gave up on it, or let it expire.
    func state(of entry: PlexDownloadEntry) async throws -> PlexDownloadState {
        do {
            let answer = try await downloadQueue(Self.queuePath + "/\(entry.queue)/items/\(entry.item)")
            switch answer.items?.first?.status {
            case "available": return .ready
            case "error", "expired", nil: return .gone
            default: return .preparing
            }
        } catch PlexError.httpStatus(404) {
            return .gone
        }
    }

    /// The video. The server answers 503 until it is ready.
    func videoRequest(_ entry: PlexDownloadEntry) -> URLRequest? {
        url(Self.queuePath + "/\(entry.queue)/item/\(entry.item)/media") { _ in }.map { authorizedRequest($0) }
    }

    static func isPreparedVideo(_ url: URL?) -> Bool {
        guard let path = url?.path else { return false }
        return path.contains(queuePath + "/") && path.hasSuffix("/media")
    }

    /// Takes a title out of the queue, and its file off the server.
    func removeDownload(_ entry: PlexDownloadEntry) async throws {
        do {
            try await sendExpectingSuccess(Self.queuePath + "/\(entry.queue)/items/\(entry.item)", query: [], method: "DELETE")
        } catch PlexError.httpStatus(404) {}
    }

    private func downloadQueue(
        _ path: String, query: [(String, String)] = [], method: String = "GET", headers: [String: String] = [:]
    ) async throws -> QueueContainer {
        let (data, status) = try await send(path, query: query, method: method, headers: headers)
        guard (200..<300).contains(status) else { throw PlexError.httpStatus(status) }
        guard let answer = try? JSONDecoder().decode(PlexResponse<QueueContainer>.self, from: data) else { throw PlexError.decoding }
        return answer.mediaContainer
    }
}
