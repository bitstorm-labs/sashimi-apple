import Foundation

/// Downloads whose subtitle files are known to be complete, by record ID,
/// persisted so the launch / foreground backfill (`backfillAllSubtitles`)
/// stops asking the server for PlaybackInfo once per download per launch.
/// Forgotten when a download is deleted or downloaded again.
enum DownloadSubtitleCompletion {
    static let defaultsKey = "downloadSubtitlesCompleteRecordIDs"

    static func completed(defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: defaultsKey) ?? [])
    }

    static func isComplete(recordID: String, defaults: UserDefaults = .standard) -> Bool {
        completed(defaults: defaults).contains(recordID)
    }

    static func markComplete(recordID: String, defaults: UserDefaults = .standard) {
        var ids = completed(defaults: defaults)
        guard ids.insert(recordID).inserted else { return }
        defaults.set(Array(ids), forKey: defaultsKey)
    }

    static func forget(recordID: String, defaults: UserDefaults = .standard) {
        var ids = completed(defaults: defaults)
        guard ids.remove(recordID) != nil else { return }
        defaults.set(Array(ids), forKey: defaultsKey)
    }

    static func clearAll(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }

    /// The completed downloads still worth checking: not yet known complete,
    /// and only while there is a network to ask.
    static func toCheck(recordIDs: [String], completed: Set<String>, isOnline: Bool) -> [String] {
        guard isOnline else { return [] }
        return recordIDs.filter { !completed.contains($0) }
    }
}
