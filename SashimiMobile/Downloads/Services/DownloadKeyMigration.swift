import Foundation

/// Per-download state kept outside SwiftData, keyed by record ID
/// ("server:item"). A record's ID changes when a legacy download (no server)
/// is bound to the active server, "legacy:<id>" becoming "<server>:<id>";
/// this carries every such store over so the download keeps its state.
///
/// Before #995 nothing moved: a rebound High/Medium/Low download lost its
/// encoding-audit entry and was flagged "saved at very low quality", with an
/// offer to delete and download it again.
enum DownloadKeyMigration {
    /// UserDefaults string-array stores keyed by record ID.
    static let recordIDSetKeys = [
        DownloadEncodingAudit.fixedRecordsKey,
        DownloadSubtitleCompletion.defaultsKey,
        DownloadSubtitlesOnServer.defaultsKey,
        DownloadArtworkCompletion.defaultsKey,
        DownloadTimelineCompletion.defaultsKey,
        DownloadManager.recoveredKey
    ]

    /// Moves the UserDefaults-backed state of `itemId` from its legacy key to
    /// `serverID`'s. The retry store is an in-memory copy, so the caller
    /// rebinds that instance (`DownloadRetryStore.rebind`) rather than its
    /// defaults, which the instance would overwrite.
    static func rebindLegacy(itemId: String, to serverID: String, defaults: UserDefaults = .standard) {
        let old = DownloadRecordKey.make(itemId: itemId, serverID: nil)
        let new = DownloadRecordKey.make(itemId: itemId, serverID: serverID)

        for key in recordIDSetKeys {
            guard var ids = defaults.stringArray(forKey: key), let index = ids.firstIndex(of: old) else { continue }
            ids.remove(at: index)
            if !ids.contains(new) { ids.append(new) }
            defaults.set(ids, forKey: key)
        }

        if let owner = DownloadOwner.userID(recordID: old, defaults: defaults) {
            if DownloadOwner.userID(recordID: new, defaults: defaults) == nil {
                DownloadOwner.set(owner, recordID: new, defaults: defaults)
            }
            DownloadOwner.set(nil, recordID: old, defaults: defaults)
        }

        if let input = DownloadEstimateStore.input(recordID: old, defaults: defaults) {
            if DownloadEstimateStore.input(recordID: new, defaults: defaults) == nil {
                DownloadEstimateStore.set(input, recordID: new, defaults: defaults)
            }
            DownloadEstimateStore.forget(recordID: old, defaults: defaults)
        }
    }
}
