import Foundation
import SwiftData

/// Rebuilds the downloads list from the files on disk after the store was
/// reset (#989).
///
/// When the downloads database is corrupt or can't be migrated it is set
/// aside and a fresh, empty one opened (`DownloadStoreLoader`). The files
/// stay in Documents/Downloads, but with no records the viewer could neither
/// play nor delete them from the app. This finds every finished download
/// folder (one holding a `video.<ext>`):
///
///     Downloads/server-<server>/<item>/video.mp4, poster.jpg, backdrop.jpg,
///                                      series_poster.jpg, subtitles/3_eng.vtt
///     Downloads/<item>/...             (legacy, from before multi-server)
///
/// and inserts a completed record for each that has none. Nothing on disk is
/// moved, renamed or deleted. Offline the record is usable straight away
/// (plays, deletes, shows its saved poster) under a placeholder name; the
/// item's real metadata is filled in from its server once online.
enum DownloadLibraryRebuilder {
    /// Set when a store is set aside; cleared once the list is rebuilt, so a
    /// launch that dies before then rebuilds on the next one.
    static let pendingKey = "downloadsRebuildPending"
    /// Whether this launch should rebuild the list: one was asked for (by
    /// `DownloadStoreLoader` when it set a store aside, on this launch or an
    /// earlier one) and the store is a real one. Never into an in-memory
    /// store, which would be lost; the request stays for the next launch.
    static func shouldRebuild(recovery: DownloadStoreLoader.Recovery, defaults: UserDefaults = .standard) -> Bool {
        recovery != .inMemory && defaults.bool(forKey: pendingKey)
    }

    /// Rebuilt records still waiting for their server's metadata.
    static let needsMetadataKey = "downloadsRebuiltNeedingMetadata"

    struct FoundSubtitle: Equatable {
        let index: Int
        let language: String
        let fileName: String
    }

    struct FoundDownload: Equatable {
        let itemId: String
        /// nil for a legacy folder.
        let serverID: String?
        let videoFileName: String
        let posterFileName: String?
        let backdropFileName: String?
        let subtitles: [FoundSubtitle]
        let totalBytes: Int64
        let dateCompleted: Date?

        var recordID: String { DownloadRecordKey.make(itemId: itemId, serverID: serverID) }
    }

    // MARK: - Scanning

    /// Every finished download under `root`. `knownServerIDs` maps a
    /// "server-<x>" folder back to the saved server whose id it was made
    /// from (folder names are path-safe copies of the id).
    static func scan(root: URL, knownServerIDs: [String] = []) -> [FoundDownload] {
        let manager = FileManager.default
        guard let children = try? manager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var found: [FoundDownload] = []
        for child in children where isDirectory(child) {
            let name = child.lastPathComponent
            if name.hasPrefix(DownloadFileManager.serverFolderPrefix) {
                let folderID = String(name.dropFirst(DownloadFileManager.serverFolderPrefix.count))
                guard !folderID.isEmpty else { continue }
                let serverID = knownServerIDs.first { DownloadFileManager.safePathComponent($0) == folderID } ?? folderID
                let items = (try? manager.contentsOfDirectory(
                    at: child,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                )) ?? []
                found += items.filter(isDirectory).compactMap { download(in: $0, serverID: serverID) }
            } else if let legacy = download(in: child, serverID: nil) {
                found.append(legacy)
            }
        }
        return found.sorted { $0.recordID < $1.recordID }
    }

    /// The download in one item folder, or nil when it holds no video (an
    /// unfinished download's folder has artwork at most).
    static func download(in directory: URL, serverID: String?) -> FoundDownload? {
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        guard let video = files.filter({ $0.lastPathComponent.hasPrefix("video.") && !isDirectory($0) })
            .min(by: { $0.lastPathComponent < $1.lastPathComponent }) else { return nil }
        let names = Set(files.map(\.lastPathComponent))
        let subtitleFiles = (try? manager.contentsOfDirectory(
            at: directory.appendingPathComponent("subtitles", isDirectory: true),
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        return FoundDownload(
            itemId: directory.lastPathComponent,
            serverID: serverID,
            videoFileName: video.lastPathComponent,
            posterFileName: names.contains("poster.jpg") ? "poster.jpg" : nil,
            backdropFileName: names.contains("backdrop.jpg") ? "backdrop.jpg" : nil,
            subtitles: subtitleFiles.compactMap { subtitle(fileName: $0.lastPathComponent) }.sorted { $0.index < $1.index },
            totalBytes: DownloadFileManager.directorySize(at: directory),
            dateCompleted: (try? video.resourceValues(forKeys: [.creationDateKey]))?.creationDate
        )
    }

    /// "<index>_<language>.vtt", as `DownloadFileManager.subtitleFileName` writes it.
    static func subtitle(fileName: String) -> FoundSubtitle? {
        guard fileName.hasSuffix(".vtt"),
              let underscore = fileName.firstIndex(of: "_"),
              let index = Int(fileName[..<underscore]) else { return nil }
        let language = String(fileName[fileName.index(after: underscore)...].dropLast(".vtt".count))
        guard !language.isEmpty else { return nil }
        return FoundSubtitle(index: index, language: language, fileName: fileName)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    // MARK: - Records

    /// Inserts a completed record for every found download without one.
    /// Returns the record IDs it created.
    @discardableResult
    static func rebuild(
        root: URL = DownloadFileManager.downloadsRoot,
        knownServerIDs: [String],
        in context: ModelContext,
        defaults: UserDefaults = .standard
    ) -> [String] {
        let existing = Set(((try? context.fetch(FetchDescriptor<DownloadedItem>())) ?? []).map(\.recordID))
        let created = scan(root: root, knownServerIDs: knownServerIDs).filter { !existing.contains($0.recordID) }
        for download in created {
            insertRecord(for: download, in: context)
            // A rebuilt record's quality is unknown: don't offer to replace
            // a good file as one of the pre-#585 low-bitrate downloads.
            DownloadEncodingAudit.markEncodedWithVideoBitrate(recordID: download.recordID, defaults: defaults)
        }
        if !created.isEmpty {
            try? context.save()
            var waiting = Set(defaults.stringArray(forKey: needsMetadataKey) ?? [])
            waiting.formUnion(created.map(\.recordID))
            defaults.set(Array(waiting), forKey: needsMetadataKey)
        }
        return created.map(\.recordID)
    }

    /// The record (and its subtitle rows) for a found download, inserted.
    @discardableResult
    static func insertRecord(for download: FoundDownload, in context: ModelContext) -> DownloadedItem {
        let record = DownloadedItem(
            itemId: download.itemId,
            name: String(localized: "Recovered download"),
            itemType: .unknown,
            quality: .high,
            serverID: download.serverID
        )
        record.status = .completed
        record.progress = 1
        record.videoFileName = download.videoFileName
        record.posterFileName = download.posterFileName
        record.backdropFileName = download.backdropFileName
        record.totalBytes = download.totalBytes
        record.downloadedBytes = download.totalBytes
        record.dateCompleted = download.dateCompleted ?? Date()
        record.dateAdded = record.dateCompleted ?? Date()
        context.insert(record)
        for found in download.subtitles {
            let subtitle = DownloadedSubtitle(
                language: found.language,
                displayTitle: found.language,
                subtitleIndex: found.index,
                fileName: found.fileName
            )
            context.insert(subtitle)
            record.subtitles.append(subtitle)
        }
        return record
    }

    // MARK: - Metadata

    /// What the server knows about the item, copied onto a rebuilt record.
    static func apply(_ item: BaseItemDto, to record: DownloadedItem) {
        record.name = item.name
        record.itemTypeRaw = (item.type ?? .unknown).rawValue
        record.seriesName = item.seriesName
        record.seasonNumber = item.parentIndexNumber
        record.episodeNumber = item.indexNumber
        record.overview = item.overview
        record.runTimeTicks = item.runTimeTicks
        record.productionYear = item.productionYear
        record.seriesId = item.seriesId
        record.seasonId = item.seasonId
    }

    /// Fills in the rebuilt records still waiting for metadata. `fetch`
    /// fetches an item from its server (nil: the active one). A record keeps
    /// waiting after a failure, unless the server says the item is gone.
    @MainActor
    static func fillMetadata(
        in context: ModelContext,
        defaults: UserDefaults = .standard,
        fetch: (_ serverID: String?, _ itemId: String) async throws -> BaseItemDto
    ) async {
        let waiting = defaults.stringArray(forKey: needsMetadataKey) ?? []
        guard !waiting.isEmpty else { return }
        var remaining = Set(waiting)
        for recordID in waiting {
            guard let (itemId, serverID) = DownloadRecordKey.split(recordID),
                  let record = DownloadPersistence.record(itemId: itemId, serverID: serverID, in: context) else {
                remaining.remove(recordID) // Deleted meanwhile.
                continue
            }
            do {
                apply(try await fetch(serverID, itemId), to: record)
                try? context.save()
                remaining.remove(recordID)
            } catch JellyfinError.httpError(statusCode: 404) {
                remaining.remove(recordID) // No longer on the server: keep the placeholder.
            } catch {
                continue // Offline or signed out: try again later.
            }
        }
        if remaining.isEmpty {
            defaults.removeObject(forKey: needsMetadataKey)
        } else {
            defaults.set(Array(remaining), forKey: needsMetadataKey)
        }
    }
}
