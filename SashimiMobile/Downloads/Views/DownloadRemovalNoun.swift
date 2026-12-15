import Foundation

/// What a Downloads removal deletes. Each case and count gets a whole
/// sentence so translations need no English plural rules.
enum DownloadRemovalNoun {
    case download, watchedDownload, watchedEpisode

    /// The confirmation's message and its destructive button's label.
    func text(count: Int, size: String) -> (message: String, confirm: String) {
        switch (self, count == 1) {
        case (.download, true):
            return (String(localized: "1 download will be removed from this device, freeing \(size)."),
                    String(localized: "Delete 1 download"))
        case (.download, false):
            return (String(localized: "\(count) downloads will be removed from this device, freeing \(size)."),
                    String(localized: "Delete \(count) downloads"))
        case (.watchedDownload, true):
            return (String(localized: "1 watched download will be removed from this device, freeing \(size)."),
                    String(localized: "Delete 1 watched download"))
        case (.watchedDownload, false):
            return (String(localized: "\(count) watched downloads will be removed from this device, freeing \(size)."),
                    String(localized: "Delete \(count) watched downloads"))
        case (.watchedEpisode, true):
            return (String(localized: "1 watched episode will be removed from this device, freeing \(size)."),
                    String(localized: "Delete 1 watched episode"))
        case (.watchedEpisode, false):
            return (String(localized: "\(count) watched episodes will be removed from this device, freeing \(size)."),
                    String(localized: "Delete \(count) watched episodes"))
        }
    }
}
