#if DEBUG
import Foundation
import os

/// Debug builds only: before Sashimi first writes to a Plex item (timeline,
/// scrobble, unscrobble, progress) or changes a part's stored track picks,
/// records the state it is about to change so `scripts/plex-progress-journal`
/// can put it back after a device session on a real account.
///
/// One file per server, `Caches/plex-progress-journal-<machineIdentifier>.json`
/// (ruling F13): Plex `ratingKey`s repeat across servers, so one shared file
/// would restore the wrong item. The file is read from disk on every call,
/// so deleting it (after a restore) starts a new session.
///
/// File schema (JSON, keys sorted; consumed by `scripts/plex-progress-journal`):
///
///     {
///       "sessionStart": 1800000000,          // Unix s, file creation, before the first write
///       "serverMachineIdentifier": "…",      // the server this file restores
///       "accountUUID": "…",                  // the account whose state this is
///       "clientIdentifier": "…",             // X-Plex-Client-Identifier, to find this device's history rows
///       "entries": {                         // by ratingKey
///         "47673": { "ratingKey": "47673", "title": "…", "type": "movie",
///                    "viewCount": 1, "lastViewedAt": 1700000000 }   // viewOffsetMs absent: no resume point
///       },
///       "parts": {                           // by part id, before the first track-pick PUT
///         "83566": { "partId": "83566", "ratingKey": "47673",
///                    "audioStreamID": 442529, "subtitleStreamID": 0 }
///       }
///     }
///
/// - `entries`: `viewOffsetMs`, `lastViewedAt` and `type` are left out when
///   Plex gave none (no resume point, never watched). `type` is Plex's (`movie`, `episode`, `season`, `show`). A
///   write to a season or show flips every episode under it, so each episode
///   gets its own entry before the write. Restore acts on leaf entries
///   (`movie`, `episode`) only and skips `season`/`show` entries, which are
///   recorded so the client knows the item is a container.
/// - `parts`: the stream ids Plex had marked `selected`; `0` means none was
///   (for subtitles: off; for audio: leave Plex's default, don't PUT).
///
/// Safety rules, because a wrong journal means a real account can't be put back:
/// - The first recorded state is kept; later writes never replace it.
/// - If the state can't be read or the file can't be saved, the record call
///   throws and the caller must not send its write.
/// - A file that can't be decoded, or belongs to another account or server,
///   is never overwritten; writes to that server are refused until it is
///   restored or removed.
actor PlexProgressJournal {
    static let shared = PlexProgressJournal(
        directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    )

    /// Whose state is recorded, and from which device.
    struct Owner: Sendable, Equatable {
        let serverMachineIdentifier: String
        let accountUUID: String
        let clientIdentifier: String
    }

    struct Entry: Codable, Equatable, Sendable {
        let ratingKey: String
        let title: String
        let type: String?
        let viewCount: Int
        let viewOffsetMs: Int?
        let lastViewedAt: Int?

        /// A season or show: restore skips it (its episodes have entries).
        var isContainer: Bool { type == "season" || type == "show" }
    }

    struct PartEntry: Codable, Equatable, Sendable {
        let partId: String
        let ratingKey: String
        /// 0: none selected.
        let audioStreamID: Int
        /// 0: none selected (subtitles off).
        let subtitleStreamID: Int
    }

    struct File: Codable, Equatable, Sendable {
        var sessionStart: Int
        var serverMachineIdentifier: String
        var accountUUID: String
        var clientIdentifier: String
        var entries: [String: Entry]
        var parts: [String: PartEntry]
    }

    enum Failure: Error, Equatable {
        /// Empty, or not safe in a file name.
        case invalidMachineIdentifier
        /// The file exists but couldn't be read or decoded.
        case unreadable
        /// The file belongs to another account or server.
        case mismatch
        case saveFailed
    }

    private let directory: URL
    private let now: @Sendable () -> Date
    private var inFlight: [String: Task<Entry, Error>] = [:]
    private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "PlexProgressJournal")

    init(directory: URL, now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.now = now
    }

    /// Records `fetchBefore()`'s state for this item once per journal file and
    /// returns the recorded entry (the existing one when already recorded).
    /// Concurrent first writes to one item share one fetch. Throws when
    /// nothing could be recorded, in which case the write must not be sent.
    @discardableResult
    func recordIfNeeded(
        _ owner: Owner, ratingKey: String,
        fetchBefore: @escaping @Sendable () async throws -> PlexMetadata
    ) async throws -> Entry {
        let url = try fileURL(owner.serverMachineIdentifier)
        if let file = try load(url) {
            try check(file, owner)
            if let entry = file.entries[ratingKey] { return entry }
        }

        let key = owner.serverMachineIdentifier + "/" + ratingKey
        if let running = inFlight[key] { return try await running.value }
        let task = Task {
            try await self.record(url: url, owner: owner, ratingKey: ratingKey, fetchBefore: fetchBefore)
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        return try await task.value
    }

    /// Records the episodes under a season or show, as just listed, that have
    /// no entry yet. One save for the whole list.
    func recordLeavesIfNeeded(_ owner: Owner, leaves: [PlexMetadata]) throws {
        let url = try fileURL(owner.serverMachineIdentifier)
        var file = try loadOrCreate(url, owner)
        var changed = false
        for leaf in leaves {
            guard let ratingKey = leaf.ratingKey, !ratingKey.isEmpty, file.entries[ratingKey] == nil else { continue }
            file.entries[ratingKey] = Self.entry(ratingKey: ratingKey, leaf)
            changed = true
        }
        if changed { try save(file, to: url) }
    }

    /// Records a part's selected streams before its first track-pick PUT; a
    /// no-op when already recorded.
    func recordPartIfNeeded(_ owner: Owner, part: PartEntry) throws {
        let url = try fileURL(owner.serverMachineIdentifier)
        var file = try loadOrCreate(url, owner)
        guard file.parts[part.partId] == nil else { return }
        file.parts[part.partId] = part
        try save(file, to: url)
    }

    /// The journal for one server, read from disk; nil when there is none or
    /// it can't be read.
    func contents(serverMachineIdentifier: String) -> File? {
        guard let url = try? fileURL(serverMachineIdentifier) else { return nil }
        return try? load(url)
    }

    // MARK: - Private

    private func record(
        url: URL, owner: Owner, ratingKey: String,
        fetchBefore: @Sendable () async throws -> PlexMetadata
    ) async throws -> Entry {
        let before = try await fetchBefore()
        // Read again after the await: another write may have been recorded meanwhile.
        var file = try loadOrCreate(url, owner)
        if let existing = file.entries[ratingKey] { return existing }
        let entry = Self.entry(ratingKey: ratingKey, before)
        file.entries[ratingKey] = entry
        try save(file, to: url)
        return entry
    }

    private static func entry(ratingKey: String, _ metadata: PlexMetadata) -> Entry {
        Entry(
            ratingKey: ratingKey, title: metadata.title ?? "", type: metadata.type,
            viewCount: metadata.viewCount ?? 0, viewOffsetMs: metadata.viewOffset, lastViewedAt: metadata.lastViewedAt
        )
    }

    private func fileURL(_ machine: String) throws -> URL {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard !machine.isEmpty, machine.unicodeScalars.allSatisfy(allowed.contains) else {
            logger.error("Plex progress journal refused a server without a usable machine identifier")
            throw Failure.invalidMachineIdentifier
        }
        return directory.appendingPathComponent("plex-progress-journal-\(machine).json")
    }

    private func check(_ file: File, _ owner: Owner) throws {
        guard file.serverMachineIdentifier == owner.serverMachineIdentifier, file.accountUUID == owner.accountUUID else {
            logger.error("Plex progress journal belongs to another account; restore or remove it first")
            throw Failure.mismatch
        }
    }

    private func loadOrCreate(_ url: URL, _ owner: Owner) throws -> File {
        if let file = try load(url) {
            try check(file, owner)
            return file
        }
        return File(
            sessionStart: Int(now().timeIntervalSince1970), serverMachineIdentifier: owner.serverMachineIdentifier,
            accountUUID: owner.accountUUID, clientIdentifier: owner.clientIdentifier, entries: [:], parts: [:]
        )
    }

    private func load(_ url: URL) throws -> File? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else {
            logger.error("Plex progress journal is unreadable; writes are refused until it is restored or removed")
            throw Failure.unreadable
        }
        return file
    }

    private func save(_ file: File, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(file).write(to: url, options: .atomic)
        } catch {
            logger.error("Plex progress journal could not be saved")
            throw Failure.saveFailed
        }
    }
}
#endif
