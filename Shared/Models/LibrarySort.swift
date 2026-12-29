import Foundation

/// What a library can be sorted by, on every platform.
enum LibrarySortOption: String, CaseIterable, Identifiable {
    case name = "SortName"
    case dateAdded = "DateCreated"
    case releaseDate = "PremiereDate"
    case rating = "CommunityRating"
    case runtime = "Runtime"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .name: return String(localized: "Name")
        case .dateAdded: return String(localized: "Date Added")
        case .releaseDate: return String(localized: "Release Date")
        case .rating: return String(localized: "Rating")
        case .runtime: return String(localized: "Runtime")
        }
    }

    /// The direction a sort starts in: newest and best first, as on Roku.
    var defaultOrder: SortOrder {
        switch self {
        case .name, .runtime: return .ascending
        case .dateAdded, .releaseDate, .rating: return .descending
        }
    }

    var icon: String {
        switch self {
        case .name: return "textformat.abc"
        case .dateAdded: return "calendar.badge.plus"
        case .releaseDate: return "calendar"
        case .rating: return "star.fill"
        case .runtime: return "clock"
        }
    }
}

enum SortOrder: String, CaseIterable {
    case ascending = "Ascending"
    case descending = "Descending"

    var displayName: String {
        switch self {
        case .ascending: return String(localized: "Ascending")
        case .descending: return String(localized: "Descending")
        }
    }

    var icon: String {
        switch self {
        case .ascending: return "arrow.up"
        case .descending: return "arrow.down"
        }
    }
}

/// A library's sort: a direction the viewer picked stays when the field
/// changes; until then each field has its own.
struct LibrarySortChoice: Equatable {
    var option: LibrarySortOption = .name
    private(set) var chosenOrder: SortOrder?

    var order: SortOrder { chosenOrder ?? option.defaultOrder }

    mutating func toggleOrder() {
        chosenOrder = order == .ascending ? .descending : .ascending
    }
}
