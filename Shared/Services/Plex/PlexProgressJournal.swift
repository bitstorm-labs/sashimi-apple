#if DEBUG
import Foundation
import os

/// Debug builds only: before Sashimi first writes to a Plex item (timeline,
/// scrobble, unscrobble, progress), records that item's watch state so
/// `scripts/plex-progress-journal` can put it back after a device session on
/// a real account.
///
/// One file per server, `plex-progress-journal-<machineIdentifier>.json`
/// (ruling F13): Plex `ratingKey`s repeat across servers, so one shared file
/// would restore the wrong item. The file is read from disk on every call,
/// so deleting it (after a restore) starts a new session.
///
/// Safety rules, because a wrong journal means a real account can't be put back:
/// - The first recorded state of an item is kept; later writes never replace it.
/// - If the state can't be read or the file can't be saved, `recordIfNeeded`
///   throws and the caller must not send its write.
/// - A file that can't be decoded, or belongs to another account or server,
///   is never overwritten; writes to that server are refused until it is
///   restored or removed.
actor PlexProgressJournal {
    static let shared = PlexProgressJournal(
        directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    )

    struct Entry: Codable, Equatable, Sendable {
        let ratingKey: String
        let title: String
        let viewCount: Int
        let viewOffsetMs: Int?
        let lastViewedAt: Int?
    }

    struct File: Codable, Equatable, Sendable {
        /// Unix seconds when the file was created, before the first write.
        var sessionStart: Int
        var serverMachineIdentifier: String
        var accountUUID: String
        var entries: [String: Entry]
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
    private var inFlight: [String: Task<Void, Error>] = [:]
    private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "PlexProgressJournal")

    init(directory: URL, now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.now = now
    }

    /// Records `fetchBefore()`'s state for this item once per journal file; a
    /// no-op when it is already recorded. Concurrent first writes to one item
    /// share one fetch. Throws when nothing could be recorded, in which case
    /// the write must not be sent.
    func recordIfNeeded(
        serverMachineIdentifier: String, accountUUID: String, ratingKey: String,
        fetchBefore: @escaping @Sendable () async throws -> PlexMetadata
    ) async throws {
        let url = try fileURL(serverMachineIdentifier: serverMachineIdentifier)
        if let file = try load(url) {
            try check(file, machine: serverMachineIdentifier, account: accountUUID)
            if file.entries[ratingKey] != nil { return }
        }

        let key = serverMachineIdentifier + "/" + ratingKey
        if let running = inFlight[key] {
            try await running.value
            return
        }
        let task = Task {
            try await self.record(
                url: url, machine: serverMachineIdentifier, account: accountUUID,
                ratingKey: ratingKey, fetchBefore: fetchBefore
            )
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        try await task.value
    }

    /// The journal for one server, read from disk; nil when there is none or
    /// it can't be read.
    func contents(serverMachineIdentifier: String) -> File? {
        guard let url = try? fileURL(serverMachineIdentifier: serverMachineIdentifier) else { return nil }
        return try? load(url)
    }

    // MARK: - Private

    private func record(
        url: URL, machine: String, account: String, ratingKey: String,
        fetchBefore: @Sendable () async throws -> PlexMetadata
    ) async throws {
        let before = try await fetchBefore()
        // Read again after the await: another item may have been recorded meanwhile.
        var file = try load(url) ?? File(
            sessionStart: Int(now().timeIntervalSince1970), serverMachineIdentifier: machine,
            accountUUID: account, entries: [:]
        )
        try check(file, machine: machine, account: account)
        guard file.entries[ratingKey] == nil else { return }
        file.entries[ratingKey] = Entry(
            ratingKey: ratingKey, title: before.title ?? "", viewCount: before.viewCount ?? 0,
            viewOffsetMs: before.viewOffset, lastViewedAt: before.lastViewedAt
        )
        try save(file, to: url)
    }

    private func fileURL(serverMachineIdentifier machine: String) throws -> URL {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard !machine.isEmpty, machine.unicodeScalars.allSatisfy(allowed.contains) else {
            logger.error("Plex progress journal refused a server without a usable machine identifier")
            throw Failure.invalidMachineIdentifier
        }
        return directory.appendingPathComponent("plex-progress-journal-\(machine).json")
    }

    private func check(_ file: File, machine: String, account: String) throws {
        guard file.serverMachineIdentifier == machine, file.accountUUID == account else {
            logger.error("Plex progress journal belongs to another account; restore or remove it first")
            throw Failure.mismatch
        }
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
