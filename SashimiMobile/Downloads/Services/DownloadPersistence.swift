import Foundation
import SwiftData

/// Background SwiftData helper for download operations.
/// Owns a dedicated serial DispatchQueue and ModelContext to keep
/// all database work off the main actor.
final class DownloadPersistence {
    struct PendingPlaybackSync {
        let itemID: String
        let positionTicks: Int64
        let serverID: String?
    }

    private let queue = DispatchQueue(label: "com.mondominator.sashimi.downloadPersistence")
    private var modelContext: ModelContext?
    /// Tests make it fail.
    var saveForgotten: (ModelContext) throws -> Void = { try $0.save() }

    func setModelContainer(_ container: ModelContainer) {
        queue.sync {
            self.modelContext = ModelContext(container)
        }
    }

    // MARK: - Record Lookup

    /// The record for exactly (itemId, serverID): fetched by item id (no
    /// whole-table read per lookup), then matched on the server in memory,
    /// since SwiftData cannot express a composite key with the existing
    /// lightweight store. A nil server id means a legacy record (one saved
    /// before multi-server) and nothing else: it used to fall back to any
    /// server's copy of the item, so a write meant for one server could land
    /// on another's record.
    static func record(itemId: String, serverID: String?, in context: ModelContext) -> DownloadedItem? {
        let descriptor = FetchDescriptor<DownloadedItem>(predicate: #Predicate { $0.itemId == itemId })
        return (try? context.fetch(descriptor))?.first { $0.serverID == serverID }
    }

    private func record(itemId: String, serverID: String?, in context: ModelContext) -> DownloadedItem? {
        Self.record(itemId: itemId, serverID: serverID, in: context)
    }

    // Status and completion are written on the main context by
    // DownloadManager (DownloadRecordWriter), not here: written from this
    // second context they reached the main one only after a merge, so the
    // retry evaluation that runs straight after a failure read the old
    // status and could skip a due retry (#995).

    func updateProgress(
        itemId: String,
        serverID: String? = nil,
        progress: Double,
        downloadedBytes: Int64,
        totalBytes: Int64
    ) {
        queue.async { [weak self] in
            guard let self, let context = self.modelContext,
                  let record = self.record(itemId: itemId, serverID: serverID, in: context) else { return }
            record.progress = progress
            record.downloadedBytes = downloadedBytes
            record.totalBytes = totalBytes
            try? context.save()
        }
    }

    // MARK: - Asset Updates (async — non-blocking)

    func updatePosterFileName(itemId: String, serverID: String? = nil, fileName: String) {
        queue.async { [weak self] in
            guard let self, let context = self.modelContext,
                  let record = self.record(itemId: itemId, serverID: serverID, in: context) else { return }
            record.posterFileName = fileName
            try? context.save()
        }
    }

    func updateBackdropFileName(itemId: String, serverID: String? = nil, fileName: String) {
        queue.async { [weak self] in
            guard let self, let context = self.modelContext,
                  let record = self.record(itemId: itemId, serverID: serverID, in: context) else { return }
            record.backdropFileName = fileName
            try? context.save()
        }
    }

    /// One row per track: a track fetched again updates its row, and drops
    /// any further ones earlier builds stored for it.
    func addSubtitle(
        itemId: String,
        serverID: String? = nil,
        language: String,
        displayTitle: String,
        subtitleIndex: Int,
        fileName: String
    ) {
        queue.async { [weak self] in
            guard let self, let context = self.modelContext,
                  let record = self.record(itemId: itemId, serverID: serverID, in: context) else { return }
            let stored = record.subtitles.filter { $0.subtitleIndex == subtitleIndex }
            if let row = stored.first {
                row.language = language
                row.displayTitle = displayTitle
                row.fileName = fileName
                for extra in stored.dropFirst() {
                    record.subtitles.removeAll { $0 === extra }
                    context.delete(extra)
                }
            } else {
                record.subtitles.append(DownloadedSubtitle(
                    language: language,
                    displayTitle: displayTitle,
                    subtitleIndex: subtitleIndex,
                    fileName: fileName
                ))
            }
            try? context.save()
        }
    }

    // MARK: - Offline Progress (async writes, sync reads)

    /// `didSave` runs on the persistence queue once the position is stored,
    /// so the offline screens can re-read it (they fetch on their own context).
    func savePlaybackPosition(
        itemId: String,
        serverID: String? = nil,
        positionTicks: Int64,
        didSave: (@Sendable () -> Void)? = nil
    ) {
        queue.async { [weak self] in
            guard let self, let context = self.modelContext,
                  let record = self.record(itemId: itemId, serverID: serverID, in: context) else { return }
            record.lastPlaybackPositionTicks = positionTicks
            record.needsProgressSync = true
            try? context.save()
            didSave?()
        }
    }

    func fetchPendingSync() -> [PendingPlaybackSync] {
        queue.sync {
            guard let context = modelContext,
                  let items = try? context.fetch(FetchDescriptor<DownloadedItem>()) else { return [] }
            return items.filter(\.needsProgressSync).map {
                PendingPlaybackSync(
                    itemID: $0.itemId,
                    positionTicks: $0.lastPlaybackPositionTicks,
                    serverID: $0.serverID
                )
            }
        }
    }

    /// Clears the flag only if the stored position is still the one that was
    /// reported: a position saved while the report was in flight stays
    /// pending and is reported next time, instead of being lost.
    func clearSyncFlag(
        itemId: String,
        serverID: String? = nil,
        reportedTicks: Int64,
        didSave: (@Sendable () -> Void)? = nil
    ) {
        queue.async { [weak self] in
            guard let self, let context = self.modelContext,
                  let record = self.record(itemId: itemId, serverID: serverID, in: context),
                  record.lastPlaybackPositionTicks == reportedTicks else { return }
            record.needsProgressSync = false
            try? context.save()
            didSave?()
        }
    }

    /// The positions of these downloads, sent or not, by record ID.
    func positions(where isIncluded: (DownloadedItem) -> Bool) -> [String: Int64] {
        queue.sync {
            guard let context = modelContext,
                  let items = try? context.fetch(FetchDescriptor<DownloadedItem>()) else { return [:] }
            let kept = items.filter { ($0.lastPlaybackPositionTicks > 0 || $0.needsProgressSync) && isIncluded($0) }
            return Dictionary(kept.map { ($0.recordID, $0.lastPlaybackPositionTicks) }, uniquingKeysWith: { first, _ in first })
        }
    }

    /// Forgets these positions, by record ID; one saved since stays.
    /// False if that could not be stored.
    func forgetPositions(_ positions: [String: Int64]) -> Bool {
        queue.sync {
            guard let context = modelContext else { return false }
            do {
                for item in try context.fetch(FetchDescriptor<DownloadedItem>())
                where positions[item.recordID] == item.lastPlaybackPositionTicks {
                    item.lastPlaybackPositionTicks = 0
                    item.needsProgressSync = false
                }
                try saveForgotten(context)
                return true
            } catch {
                context.rollback()
                return false
            }
        }
    }

    /// The position is not to be sent any more, whatever it is.
    func dropUnsentPosition(itemId: String, serverID: String?, didSave: @escaping @Sendable () -> Void) {
        queue.async { [weak self] in
            guard let self, let context = self.modelContext,
                  let record = self.record(itemId: itemId, serverID: serverID, in: context),
                  record.needsProgressSync else { return }
            record.needsProgressSync = false
            try? context.save()
            didSave()
        }
    }

    /// Waits for every write queued so far (tests, and callers that must
    /// read their own write back).
    func flush() {
        queue.sync {}
    }
}

/// Status writes on the main context, the one the rows' @Query and the
/// manager's own reads use, so a status is visible to the very next read.
@MainActor
enum DownloadRecordWriter {
    static func setStatus(
        itemId: String,
        serverID: String?,
        status: DownloadStatus,
        errorMessage: String? = nil,
        in context: ModelContext
    ) {
        guard let record = DownloadPersistence.record(itemId: itemId, serverID: serverID, in: context) else { return }
        record.status = status
        record.errorMessage = errorMessage
        try? context.save()
    }

    static func markCompleted(
        itemId: String,
        serverID: String?,
        videoFileName: String,
        totalBytes: Int64,
        in context: ModelContext
    ) {
        guard let record = DownloadPersistence.record(itemId: itemId, serverID: serverID, in: context) else { return }
        record.videoFileName = videoFileName
        record.totalBytes = totalBytes
        record.status = .completed
        record.errorMessage = nil
        record.dateCompleted = Date()
        record.progress = 1.0
        try? context.save()
    }
}
