import Foundation

/// The user each download was queued as, by record ID. Edit Server can sign a
/// saved server in as someone else under the same ID, and one user's downloads
/// must not go on with another's sign-in. Kept outside SwiftData like the
/// other per-download state: no schema change.
///
/// Downloads queued before this was kept got theirs once, from the saved
/// server (`DownloadManager.noteOwnersOnce`); one without a server has none.
/// The note goes when the download finishes or is deleted.
enum DownloadOwner {
    static let defaultsKey = "downloadOwnerUserIDs"
    static let notedKey = "downloadOwnersNoted"

    /// On a download that is left to the viewer: retrying it makes it theirs.
    static var retryMessage: String { String(localized: "Retry to download this as the current user.") }

    static func userID(recordID: String, defaults: UserDefaults = .standard) -> String? {
        all(defaults)[recordID]
    }

    /// `userID` nil forgets it.
    static func set(_ userID: String?, recordID: String, defaults: UserDefaults = .standard) {
        var owners = all(defaults)
        guard owners[recordID] != userID else { return }
        owners[recordID] = userID
        defaults.set(owners, forKey: defaultsKey)
    }

    static func clearAll(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }

    private static func all(_ defaults: UserDefaults) -> [String: String] {
        defaults.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
    }
}
