import Foundation

/// How a library's items are laid out (#497). One choice per library,
/// remembered on this device; Poster until someone picks another.
enum LibraryViewMode: String, CaseIterable, Identifiable, Sendable {
    /// 2:3 covers in a grid (round avatars in a YouTube library).
    case poster
    /// 16:9 backdrop art in a grid.
    case thumbnails
    /// Rows with a small cover, metadata and two lines of plot.
    case infoList
    /// Dense rows: title and year.
    case list

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .poster: return String(localized: "Poster", comment: "library view mode: grid of covers")
        case .thumbnails: return String(localized: "Thumbnails", comment: "library view mode: grid of wide images")
        case .infoList: return String(localized: "Info List", comment: "library view mode: rows with details")
        case .list: return String(localized: "List", comment: "library view mode: compact rows")
        }
    }

    var systemImage: String {
        switch self {
        case .poster: return "square.grid.3x2"
        case .thumbnails: return "rectangle.grid.2x2"
        case .infoList: return "list.bullet.rectangle"
        case .list: return "list.bullet"
        }
    }

    /// Whether the mode lays items out as rows rather than a grid.
    var isList: Bool { self == .infoList || self == .list }
}

/// Remembers each library's view mode on this device (UserDefaults).
enum LibraryViewModeStore {
    static func key(libraryID: String) -> String { "libraryViewMode.\(libraryID)" }

    static func mode(for libraryID: String, defaults: UserDefaults = .standard) -> LibraryViewMode {
        defaults.string(forKey: key(libraryID: libraryID)).flatMap(LibraryViewMode.init(rawValue:)) ?? .poster
    }

    static func set(_ mode: LibraryViewMode, for libraryID: String, defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: key(libraryID: libraryID))
    }
}
