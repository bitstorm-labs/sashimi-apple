import Foundation

// Compiled into both the app (Shared/) and the TopShelf extension (project.yml
// lists this one file under TopShelf's sources), so it may import Foundation
// only.

/// One Continue Watching entry in the app-group store the Top Shelf reads.
/// Only what a sectioned shelf can show: `TVTopShelfSectionedItem` has a title,
/// an image and a progress bar, and no second line of text.
struct TopShelfItem: Codable, Equatable {
    static let appGroupIdentifier = "group.com.mondominator.sashimi"
    static let defaultsKey = "continueWatchingItems"
    static let urlScheme = "sashimi"

    let id: String
    let name: String
    let imageURL: String
    /// 0.0-1.0, the range `TVTopShelfSectionedItem.playbackProgress` expects.
    let progress: Double

    var playURL: URL? { URL(string: "\(Self.urlScheme)://play/\(id)") }
    var displayURL: URL? { URL(string: "\(Self.urlScheme)://item/\(id)") }

    /// The property-list form UserDefaults stores (an array of these).
    var propertyList: [String: Any] {
        [
            "id": id,
            "name": name,
            "imageURL": imageURL,
            "progress": progress
        ]
    }

    /// nil when a field the shelf cannot do without is missing. Keys it doesn't
    /// know (older app versions also wrote a subtitle and a type) are ignored.
    init?(propertyList: [String: Any]) {
        guard let id = propertyList["id"] as? String,
              let name = propertyList["name"] as? String,
              let imageURL = propertyList["imageURL"] as? String else { return nil }
        self.id = id
        self.name = name
        self.imageURL = imageURL
        self.progress = propertyList["progress"] as? Double ?? 0
    }

    init(id: String, name: String, imageURL: String, progress: Double) {
        self.id = id
        self.name = name
        self.imageURL = imageURL
        self.progress = progress
    }

    static func store(_ items: [TopShelfItem], in defaults: UserDefaults) {
        defaults.set(items.map(\.propertyList), forKey: defaultsKey)
    }

    static func load(from defaults: UserDefaults) -> [TopShelfItem] {
        let rows = defaults.array(forKey: defaultsKey) as? [[String: Any]] ?? []
        return rows.compactMap(TopShelfItem.init(propertyList:))
    }
}
