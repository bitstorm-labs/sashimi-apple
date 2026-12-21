import Foundation

enum DownloadFileManager {
    // MARK: - Directory Paths

    /// Tests that delete or fill the Downloads folder point it at a temporary
    /// directory so they never touch the real one.
    nonisolated(unsafe) static var rootOverrideForTests: URL?

    static var downloadsRoot: URL {
        if let rootOverrideForTests { return rootOverrideForTests }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
    }

    static func itemDirectory(for itemId: String, serverID: String? = nil, root: URL = downloadsRoot) -> URL {
        guard let serverID, !serverID.isEmpty else {
            // Preserve the path used by pre-multi-server downloads.
            return root.appendingPathComponent(safePathComponent(itemId), isDirectory: true)
        }
        return root
            .appendingPathComponent("\(serverFolderPrefix)\(safePathComponent(serverID))", isDirectory: true)
            .appendingPathComponent(safePathComponent(itemId), isDirectory: true)
    }

    /// A server's downloads live in "server-<id>"; anything else directly in
    /// the root is a legacy item folder.
    static let serverFolderPrefix = "server-"

    /// Where a screen's download of `itemId` may be. A screen opened without
    /// a server id shows the active server's item: new downloads live under
    /// that server's folder, and a legacy download (from before
    /// multi-server) in the unscoped one, so both are candidates, scoped
    /// first. Looking only in the legacy folder left offline artwork missing
    /// on every page opened without a server id.
    static func candidateItemDirectories(
        for itemId: String,
        serverID: String?,
        activeServerID: String?,
        root: URL = downloadsRoot
    ) -> [URL] {
        if let serverID, !serverID.isEmpty {
            return [itemDirectory(for: itemId, serverID: serverID, root: root)]
        }
        var directories: [URL] = []
        if let activeServerID, !activeServerID.isEmpty {
            directories.append(itemDirectory(for: itemId, serverID: activeServerID, root: root))
        }
        directories.append(itemDirectory(for: itemId, root: root))
        return directories
    }

    /// The first of `fileNames` that exists in one of the item's candidate
    /// directories (each directory is tried with every name before the next).
    static func existingFile(
        named fileNames: [String],
        itemId: String,
        serverID: String?,
        activeServerID: String?,
        root: URL = downloadsRoot
    ) -> URL? {
        for directory in candidateItemDirectories(for: itemId, serverID: serverID, activeServerID: activeServerID, root: root) {
            for fileName in fileNames {
                let url = directory.appendingPathComponent(fileName)
                if FileManager.default.fileExists(atPath: url.path) { return url }
            }
        }
        return nil
    }

    static func subtitlesDirectory(for itemId: String, serverID: String? = nil) -> URL {
        itemDirectory(for: itemId, serverID: serverID)
            .appendingPathComponent("subtitles", isDirectory: true)
    }

    private static let pathSafe = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")

    /// One path component built from a string the server sent (an id, a
    /// track's language or title). Anything but ASCII letters, digits, `-`,
    /// `_` and `.` becomes `_`, and `.`/`..` can't survive, so no server value
    /// can climb out of its directory or create one. Jellyfin and Plex ids are
    /// hex or digits, so existing download folders keep their names.
    static func safePathComponent(_ value: String) -> String {
        let mapped = String(String.UnicodeScalarView(value.unicodeScalars.map { pathSafe.contains($0) ? $0 : "_" }))
        if mapped.isEmpty || mapped.allSatisfy({ $0 == "." }) {
            return String(repeating: "_", count: max(mapped.count, 1))
        }
        return mapped
    }

    /// A container or file extension from the server: short and alphanumeric,
    /// else the default.
    static func safeExtension(_ value: String?, default fallback: String = "mp4") -> String {
        guard let value = value?.lowercased(), (1...8).contains(value.count),
              value.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII }) else {
            return fallback
        }
        return value
    }

    // MARK: - Directory Management

    static func createItemDirectory(for itemId: String, serverID: String? = nil) throws {
        let dir = itemDirectory(for: itemId, serverID: serverID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Exclude from iCloud backup
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableDir = dir
        try mutableDir.setResourceValues(resourceValues)
    }

    static func createSubtitlesDirectory(for itemId: String, serverID: String? = nil) throws {
        let dir = subtitlesDirectory(for: itemId, serverID: serverID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    static func deleteItemDirectory(for itemId: String, serverID: String? = nil) throws {
        let dir = itemDirectory(for: itemId, serverID: serverID)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    /// Moves a legacy unscoped download into the active server namespace when
    /// an older record is first reused. Existing files remain playable while
    /// new copies from another server get an independent directory.
    static func migrateItemDirectory(itemId: String, to serverID: String) throws -> Bool {
        let legacy = itemDirectory(for: itemId)
        let scoped = itemDirectory(for: itemId, serverID: serverID)
        guard FileManager.default.fileExists(atPath: legacy.path) else {
            // There is no legacy payload to move, so rebinding the record is safe.
            return true
        }
        guard !FileManager.default.fileExists(atPath: scoped.path) else {
            // Do not guess which directory is authoritative when both exist.
            return false
        }
        try FileManager.default.createDirectory(
            at: scoped.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.moveItem(at: legacy, to: scoped)
        return true
    }

    // MARK: - File Paths

    static func videoPath(for itemId: String, container: String, serverID: String? = nil) -> URL {
        let ext = safeExtension(container)
        return itemDirectory(for: itemId, serverID: serverID).appendingPathComponent("video.\(ext)")
    }

    static func posterPath(for itemId: String, serverID: String? = nil) -> URL {
        itemDirectory(for: itemId, serverID: serverID).appendingPathComponent("poster.jpg")
    }

    static func backdropPath(for itemId: String, serverID: String? = nil) -> URL {
        itemDirectory(for: itemId, serverID: serverID).appendingPathComponent("backdrop.jpg")
    }

    static func subtitlePath(for itemId: String, index: Int, language: String, serverID: String? = nil) -> URL {
        subtitlesDirectory(for: itemId, serverID: serverID)
            .appendingPathComponent(subtitleFileName(index: index, language: language))
    }

    /// The language (or, without one, the track's title) comes from the
    /// server, so it is made path-safe and kept short; the index alone keeps
    /// names unique.
    static func subtitleFileName(index: Int, language: String) -> String {
        "\(index)_\(safePathComponent(String(language.prefix(32)))).vtt"
    }

    /// A stored subtitle file name resolved inside the item's subtitles
    /// folder, or nil if it would land outside it. Names saved before
    /// `subtitleFileName` may hold a `/` ("Spanish / Forced"): those still
    /// resolve inside and keep working; a `..` that escapes does not.
    static func storedSubtitleURL(fileName: String, itemId: String, serverID: String? = nil) -> URL? {
        let directory = subtitlesDirectory(for: itemId, serverID: serverID).standardizedFileURL
        let url = directory.appendingPathComponent(fileName).standardizedFileURL
        guard url.path.hasPrefix(directory.path + "/") else { return nil }
        return url
    }

    // MARK: - File Operations

    static func moveFile(from source: URL, to destination: URL) throws {
        // Ensure parent directory exists
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        // Remove existing file if present
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }

        try FileManager.default.moveItem(at: source, to: destination)
    }

    static func fileExists(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    // MARK: - Storage Calculations

    static func totalDownloadsSize(root: URL = downloadsRoot) -> Int64 {
        directorySize(at: root)
    }

    static func itemSize(for itemId: String, serverID: String? = nil) -> Int64 {
        directorySize(at: itemDirectory(for: itemId, serverID: serverID))
    }

    static func directorySize(at url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let resourceValues = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
                  let fileSize = resourceValues.fileSize else {
                continue
            }
            total += Int64(fileSize)
        }
        return total
    }

    static func availableDiskSpace() -> Int64 {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let available = values.volumeAvailableCapacityForImportantUsage else {
            return 0
        }
        return available
    }

    // MARK: - Cleanup

    static func deleteAllDownloads() throws {
        if FileManager.default.fileExists(atPath: downloadsRoot.path) {
            try FileManager.default.removeItem(at: downloadsRoot)
        }
    }
}

/// Storage figures for the Downloads screen and Settings. Walking the whole
/// Downloads folder is slow with many files, and both screens used to do it
/// (and ask the volume for free space) in `body`, which the Downloads list
/// re-runs every half second while anything downloads. Now it is computed
/// off the main actor when the downloads change, and cached in view state.
struct DownloadStorageSummary: Equatable, Sendable {
    let usedBytes: Int64
    let availableBytes: Int64

    var usedText: String { ByteCountFormatter.string(fromByteCount: usedBytes, countStyle: .file) }
    var availableText: String { ByteCountFormatter.string(fromByteCount: availableBytes, countStyle: .file) }

    static func compute(root: URL = DownloadFileManager.downloadsRoot) -> DownloadStorageSummary {
        DownloadStorageSummary(
            usedBytes: DownloadFileManager.totalDownloadsSize(root: root),
            availableBytes: DownloadFileManager.availableDiskSpace()
        )
    }

    /// `compute`, off the main actor.
    static func load() async -> DownloadStorageSummary {
        await Task.detached(priority: .utility) { compute() }.value
    }
}
