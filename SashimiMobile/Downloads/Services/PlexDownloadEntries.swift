import Foundation

/// What a Plex server is preparing for this device (`PlexDownloadEntry`), by
/// download: kept over a relaunch, so that a video is prepared once and taken
/// off the server afterwards.
enum PlexDownloadEntries {
    static let key = "plexDownloadEntries"
    /// How many videos may be on their way at once: each takes up room on the
    /// server until it is fetched.
    static let limit = 3

    struct Kept: Codable, Equatable {
        let entry: PlexDownloadEntry
        let quality: DownloadQuality
        let added: Date
    }

    /// The text track the server puts into the video.
    struct Subtitle: Codable, Equatable {
        let index: Int
        let language: String
        let title: String
    }

    private struct Stored: Codable {
        var kept: [String: Kept] = [:]
        /// By server ID, those to be taken off it.
        var done: [String: [PlexDownloadEntry]] = [:]
        var subtitles: [String: Subtitle] = [:]
    }

    private static let lock = NSLock()

    static func kept(_ recordID: String) -> Kept? { read().kept[recordID] }
    static var keptIDs: [String] { Array(read().kept.keys) }
    static func subtitle(_ recordID: String) -> Subtitle? { read().subtitles[recordID] }
    static var subtitles: [String: Subtitle] { read().subtitles }
    static var done: [String: [PlexDownloadEntry]] { read().done }

    static func keep(_ kept: Kept, subtitle: Subtitle?, recordID: String) {
        change {
            finish(recordID, in: &$0)
            $0.kept[recordID] = kept
            $0.subtitles[recordID] = subtitle
        }
    }

    /// Fetched, or no longer wanted.
    static func finish(_ recordID: String) {
        guard kept(recordID) != nil else { return }
        change { finish(recordID, in: &$0) }
    }

    static func finishAll() {
        change { stored in
            Array(stored.kept.keys).forEach { finish($0, in: &stored) }
            stored.subtitles = [:]
        }
    }

    static func forgetSubtitle(_ recordID: String) {
        guard subtitle(recordID) != nil else { return }
        change { $0.subtitles[recordID] = nil }
    }

    /// Off the server, or out of reach for good.
    static func forget(_ entries: [PlexDownloadEntry], serverID: String) {
        change { stored in
            let left = (stored.done[serverID] ?? []).filter { !entries.contains($0) }
            stored.done[serverID] = left.isEmpty ? nil : left
        }
    }

    /// How long to leave the server alone before asking for the video again:
    /// a short film is ready in seconds, a long one takes many minutes.
    static func wait(since added: Date, now: Date = Date()) -> TimeInterval {
        min(max(now.timeIntervalSince(added) / 4, 5), 120)
    }

    private static func finish(_ recordID: String, in stored: inout Stored) {
        guard let kept = stored.kept.removeValue(forKey: recordID),
              let serverID = DownloadRecordKey.split(recordID)?.serverID else { return }
        stored.done[serverID, default: []].append(kept.entry)
    }

    private static func read() -> Stored {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) } ?? Stored()
    }

    private static func change(_ change: (inout Stored) -> Void) {
        lock.withLock {
            var stored = read()
            change(&stored)
            UserDefaults.standard.set(try? JSONEncoder().encode(stored), forKey: key)
        }
    }
}
