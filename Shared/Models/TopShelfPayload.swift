import Foundation

// Compiled into both the app (Shared/) and the TopShelf extension (project.yml
// lists this one file under TopShelf's sources), so it may import Foundation
// only.

/// One Continue Watching entry in the app-group store the Top Shelf reads.
struct TopShelfItem: Codable, Equatable {
    static let appGroupIdentifier = "group.com.mondominator.sashimi"
    static let defaultsKey = "continueWatchingItems"
    static let urlScheme = "sashimi"

    let id: String
    let name: String
    let subtitle: String
    let imageURL: String
    let type: String
    /// 0.0-1.0, the range `TVTopShelfSectionedItem.playbackProgress` expects.
    let progress: Double

    var playURL: URL? { URL(string: "\(Self.urlScheme)://play/\(id)") }
    var displayURL: URL? { URL(string: "\(Self.urlScheme)://item/\(id)") }

    /// The property-list form UserDefaults stores (an array of these).
    var propertyList: [String: Any] {
        [
            "id": id,
            "name": name,
            "subtitle": subtitle,
            "imageURL": imageURL,
            "type": type,
            "progress": progress
        ]
    }

    /// nil when a field the shelf cannot do without is missing. `subtitle`,
    /// `type` and `progress` are optional so a row written by an older app
    /// version still loads.
    init?(propertyList: [String: Any]) {
        guard let id = propertyList["id"] as? String,
              let name = propertyList["name"] as? String,
              let imageURL = propertyList["imageURL"] as? String else { return nil }
        self.id = id
        self.name = name
        self.imageURL = imageURL
        self.subtitle = propertyList["subtitle"] as? String ?? ""
        self.type = propertyList["type"] as? String ?? "unknown"
        self.progress = propertyList["progress"] as? Double ?? 0
    }

    init(id: String, name: String, subtitle: String, imageURL: String, type: String, progress: Double) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.imageURL = imageURL
        self.type = type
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
