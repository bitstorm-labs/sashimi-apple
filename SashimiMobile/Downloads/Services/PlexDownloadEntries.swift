import Foundation

/// What a Plex server is preparing for this device (`PlexDownloadEntry`), by
/// download: kept over a relaunch, so that a video is prepared once and taken
/// off the server afterwards.
enum PlexDownloadEntries {
    static let key = "plexDownloadEntries"
    /// How many videos may be on their way at once: each takes up room on the
    /// server until it is fetched.
    static let limit = 3

    /// How long a video may take to be prepared, the server's other work
    /// included.
    static let patience: TimeInterval = 12 * 60 * 60

    /// How long one keeps others from being prepared: it may be stuck.
    static let turn: TimeInterval = 60 * 60

    /// The server is preparing enough for this device already.
    struct NoRoom: Error {}

    static func holdsUpOthers(_ recordID: String) -> Bool {
        kept(recordID).map { DownloadClock.now.timeIntervalSince($0.added) < turn } ?? false
    }

    /// What to do about a video that the server doesn't hand out yet.
    enum Step: Equatable {
        /// It is still at work.
        case askLater(TimeInterval)
        /// The permission for it is too old to count.
        case askAgainWhetherAllowed
        case giveUp
        /// The server no longer has it.
        case prepareAgain
    }

    static func step(
        status: Int, state: PlexDownloadState?, added: Date, allowedAt: Date?, now: Date = DownloadClock.now
    ) -> Step {
        // Ready, and yet not found: it won't turn up.
        if state == .gone || (state == .ready && status == 404) { return .prepareAgain }
        if now.timeIntervalSince(added) >= patience { return .giveUp }
        guard let allowedAt, now.timeIntervalSince(allowedAt) < DownloadVideoAnswer.lifetime else { return .askAgainWhetherAllowed }
        return .askLater(wait(since: added, now: now))
    }

    struct Kept: Codable, Equatable {
        let entry: PlexDownloadEntry
        let quality: DownloadQuality
        var added: Date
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

    static func kept(_ recordID: String) -> Kept? { read().kept[recordID] }
    static var keptIDs: [String] { Array(read().kept.keys) }
    static func subtitle(_ recordID: String) -> Subtitle? { read().subtitles[recordID] }
    static var subtitles: [String: Subtitle] { read().subtitles }
    static var done: [String: [PlexDownloadEntry]] { read().done }

    @MainActor static func keep(_ kept: Kept, subtitle: Subtitle?, recordID: String) {
        change {
            finish(recordID, in: &$0)
            $0.kept[recordID] = kept
            $0.subtitles[recordID] = subtitle
        }
    }

    /// Fetched, or no longer wanted.
    @MainActor static func finish(_ recordID: String) {
        guard kept(recordID) != nil else { return }
        change { finish(recordID, in: &$0) }
    }

    /// The viewer, or a retry, starts over: so does the wait.
    @MainActor static func restartWait(_ recordID: String) {
        guard kept(recordID) != nil else { return }
        change { $0.kept[recordID]?.added = DownloadClock.now }
    }

    @MainActor static func finishAll() {
        change { stored in
            Array(stored.kept.keys).forEach { finish($0, in: &stored) }
            stored.subtitles = [:]
        }
    }

    @MainActor static func forgetSubtitle(_ recordID: String) {
        guard subtitle(recordID) != nil else { return }
        change { $0.subtitles[recordID] = nil }
    }

    /// Off the server, or out of reach for good.
    @MainActor static func forget(_ entries: [PlexDownloadEntry], serverID: String) {
        change { stored in
            let left = (stored.done[serverID] ?? []).filter { !entries.contains($0) }
            stored.done[serverID] = left.isEmpty ? nil : left
        }
    }

    /// How long to leave the server alone before asking for the video again:
    /// a short film is ready in seconds, a long one takes many minutes.
    static func wait(since added: Date, now: Date = DownloadClock.now) -> TimeInterval {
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

    /// On the main thread, which is all that keeps two changes apart. Not a
    /// lock: a change to UserDefaults made elsewhere waits for the main thread
    /// (`SettingsSyncService` observes it there), which could be waiting for
    /// that lock.
    @MainActor private static func change(_ change: (inout Stored) -> Void) {
        var stored = read()
        change(&stored)
        UserDefaults.standard.set(try? JSONEncoder().encode(stored), forKey: key)
    }
}
