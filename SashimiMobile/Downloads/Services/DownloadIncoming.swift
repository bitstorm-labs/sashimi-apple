import Foundation

/// The app's side of the background session's tasks, by task number. Kept in
/// UserDefaults because tasks outlive the app, and because the session's own
/// thread reads it, also before the app has matched its tasks with its records.
enum DownloadTaskMap {
    struct Entry: Equatable {
        let itemId: String
        let serverID: String?
        /// One try at the download. Task numbers can come round again.
        let attempt: String

        var recordID: String { DownloadRecordKey.make(itemId: itemId, serverID: serverID) }
    }

    private static let itemKey = "downloadTaskMap"
    private static let serverKey = "downloadTaskServerMap"
    private static let attemptKey = "downloadTaskAttemptMap"

    static func entry(_ taskIdentifier: Int) -> Entry? {
        let key = String(taskIdentifier)
        return map(itemKey)[key].map { entry(key, itemId: $0, servers: map(serverKey), attempts: map(attemptKey)) }
    }

    static func entries() -> [Int: Entry] {
        let servers = map(serverKey)
        let attempts = map(attemptKey)
        return map(itemKey).reduce(into: [:]) { result, item in
            guard let taskIdentifier = Int(item.key) else { return }
            result[taskIdentifier] = entry(item.key, itemId: item.value, servers: servers, attempts: attempts)
        }
    }

    /// A task that is about to start.
    static func add(_ taskIdentifier: Int, itemId: String, serverID: String?) {
        let key = String(taskIdentifier)
        update(serverKey) { $0[key] = serverID }
        update(attemptKey) { $0[key] = UUID().uuidString }
        // Last: with it the entry exists.
        update(itemKey) { $0[key] = itemId }
    }

    static func remove(_ taskIdentifiers: some Collection<Int>) {
        guard !taskIdentifiers.isEmpty else { return }
        for name in [itemKey, serverKey, attemptKey] {
            update(name) { map in taskIdentifiers.forEach { map[String($0)] = nil } }
        }
    }

    static func removeAll() {
        for name in [itemKey, serverKey, attemptKey] { UserDefaults.standard.removeObject(forKey: name) }
    }

    /// A download from before servers were stored now belongs to `serverID`.
    static func rebindLegacy(itemId: String, to serverID: String) {
        let legacy = entries().filter { $0.value.itemId == itemId && $0.value.serverID == nil }
        guard !legacy.isEmpty else { return }
        update(serverKey) { map in legacy.keys.forEach { map[String($0)] = serverID } }
    }

    /// Tasks started by a version that stored no attempt go by their number.
    private static func entry(_ key: String, itemId: String, servers: [String: String], attempts: [String: String]) -> Entry {
        Entry(itemId: itemId, serverID: servers[key], attempt: attempts[key] ?? "task-\(key)")
    }

    private static func map(_ name: String) -> [String: String] {
        UserDefaults.standard.dictionary(forKey: name) as? [String: String] ?? [:]
    }

    private static func update(_ name: String, _ change: (inout [String: String]) -> Void) {
        var changed = map(name)
        change(&changed)
        UserDefaults.standard.set(changed, forKey: name)
    }
}

/// Finished files on their way in (#1141). The session finishes a download on
/// its own thread, where the file must be moved at once. It only goes into
/// this hidden folder; what becomes of it is decided on the main thread, like
/// everything else about a download, so that nothing can come in between.
///
/// A file is named after its attempt. `DownloadTaskMap` says which download
/// that is; once the attempt is forgotten there, the file belongs to nothing.
enum DownloadIncoming {
    struct File: Equatable {
        let url: URL
        let attempt: String
        let fileExtension: String
    }

    static var folder: URL {
        DownloadFileManager.downloadsRoot.appendingPathComponent(".incoming", isDirectory: true)
    }

    private static let lock = NSLock()
    /// Attempts whose file is being prepared right now.
    nonisolated(unsafe) private static var preparing: Set<String> = []
    private static let preparingExtension = "part"

    /// Moves a finished file in. Any thread. `prepare` may still change it:
    /// until that is done it carries a name that `files` leaves out.
    static func receive(_ location: URL, attempt: String, fileExtension: String, prepare: (URL) -> Void) throws {
        var folder = Self.folder
        let part = folder.appendingPathComponent("\(attempt).\(preparingExtension)")
        _ = lock.withLock { preparing.insert(attempt) }
        defer { _ = lock.withLock { preparing.remove(attempt) } }
        try DownloadFileManager.moveFile(from: location, to: part)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        prepare(part)
        try DownloadFileManager.moveFile(from: part, to: folder.appendingPathComponent("\(attempt).\(fileExtension)"))
    }

    /// Whether a finished file is just coming in for one of these attempts.
    static func isPreparing(anyOf attempts: Set<String>) -> Bool {
        lock.withLock { !preparing.isDisjoint(with: attempts) }
    }

    /// The files that are ready. Removes what an app killed while preparing
    /// one left behind.
    static func files() -> [File] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        // After the listing: one that is done by now has its real name.
        let busy = lock.withLock { preparing }
        return urls.compactMap { url in
            let file = File(
                url: url, attempt: url.deletingPathExtension().lastPathComponent, fileExtension: url.pathExtension)
            guard file.fileExtension == preparingExtension else { return file }
            if !busy.contains(file.attempt) { discard(file) }
            return nil
        }
    }

    static func discard(_ file: File) {
        try? FileManager.default.removeItem(at: file.url)
    }

    static func discard(attempts: Set<String>) {
        files().filter { attempts.contains($0.attempt) }.forEach(discard)
    }
}
