import Foundation

/// Downloads whose subtitle files are known to be complete, by record ID,
/// persisted so the launch / foreground backfill (`backfillAssets`)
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

    /// Whether a track refused with this status may be served later: a
    /// sign-in, rate limit or gateway problem. A 500 is Jellyfin's answer for
    /// a track it can't turn into VTT, so that one is final (#824).
    static func mayPass(httpStatus: Int) -> Bool {
        [401, 403, 408, 429, 502, 503, 504].contains(httpStatus)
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
}

/// Downloads known to have subtitles on the server that can be saved with
/// them, by record ID, whether or not they have been fetched: what the
/// Downloads screen needs to say they are still to come
/// (`DownloadManager.subtitlesWaitingForWiFi`) without asking the server.
/// A download the server has not described yet is not listed.
enum DownloadSubtitlesOnServer {
    static let defaultsKey = "downloadSubtitlesOnServerRecordIDs"

    static func recordIDs(defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: defaultsKey) ?? [])
    }

    static func set(_ hasSubtitles: Bool, recordID: String, defaults: UserDefaults = .standard) {
        let ids = recordIDs(defaults: defaults)
        guard ids.contains(recordID) != hasSubtitles else { return }
        defaults.set(Array(hasSubtitles ? ids.union([recordID]) : ids.subtracting([recordID])), forKey: defaultsKey)
    }

    static func clearAll(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }
}

/// Downloads whose artwork is settled, by record ID: each image is on disk or
/// the server has none. The rest are asked for again (`backfillAssets`), and
/// so is a poster it had none of, once a launch.
enum DownloadArtworkCompletion {
    static let defaultsKey = "downloadArtworkCompleteRecordIDs"

    static func completed(defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: defaultsKey) ?? [])
    }

    static func isComplete(recordID: String, defaults: UserDefaults = .standard) -> Bool {
        completed(defaults: defaults).contains(recordID)
    }

    static func markComplete(recordID: String, defaults: UserDefaults = .standard) {
        let ids = defaults.stringArray(forKey: defaultsKey) ?? []
        if !ids.contains(recordID) { defaults.set(ids + [recordID], forKey: defaultsKey) }
    }

    static func forget(recordID: String, defaults: UserDefaults = .standard) {
        let ids = defaults.stringArray(forKey: defaultsKey) ?? []
        if ids.contains(recordID) { defaults.set(ids.filter { $0 != recordID }, forKey: defaultsKey) }
    }

    static func clearAll(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }

    /// Whether this answer means the server has no such image, so asking again
    /// is pointless. A refused sign-in or a server error may pass.
    static func isMissing(httpStatus: Int) -> Bool {
        [400, 404, 410].contains(httpStatus)
    }
}
