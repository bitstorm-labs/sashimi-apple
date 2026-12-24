import Foundation

/// A button on a detail page's main action row (#760). Navigation (Go to
/// Series / Season) and Add to Channel are not here: they live in More.
enum DetailRowAction: Equatable {
    case play
    case startOver
    case shuffle
    case trailer
    case watched
    case download
    /// Add to List (shared lists): right before More, on movies, shows and
    /// episodes. Never in the More menu (owner decision, 2026-10-27).
    case addToList
    case more

    /// The main row for an item: Play, Start Over (with progress; for a
    /// series, the progress of the episode Play resumes), Shuffle (series),
    /// Trailer (a local trailer, not on episodes), Watched, Download (where
    /// the platform has downloads), Add to List (movies, shows, episodes),
    /// More. `offersPlay` is false for a series with nothing to play.
    ///
    /// `lateButtonsLast` (iPhone, iPad, Mac): on movies and shows, Start Over
    /// and Trailer go after More, in the order the page learns of them. They
    /// can come in after the page has opened, and would push the rest along
    /// under a finger (#1168).
    static func mainRow(
        for itemType: ItemType?,
        hasProgress: Bool,
        hasTrailer: Bool,
        supportsDownloads: Bool,
        supportsLists: Bool = false,
        offersPlay: Bool = true,
        lateButtonsLast: Bool = false
    ) -> [DetailRowAction] {
        let lateLast = lateButtonsLast && itemType != .episode
        let startOver: [DetailRowAction] = hasProgress ? [.startOver] : []
        let trailer: [DetailRowAction] = hasTrailer && itemType != .episode ? [.trailer] : []
        var row: [DetailRowAction] = offersPlay ? [.play] : []
        if !lateLast { row += startOver }
        if itemType == .series { row.append(.shuffle) }
        if !lateLast { row += trailer }
        row.append(.watched)
        if supportsDownloads { row.append(.download) }
        if supportsLists, [.movie, .series, .episode].contains(itemType) { row.append(.addToList) }
        row.append(.more)
        // A show's own progress is its next episode's, the last to be known;
        // a movie's comes with the row it was opened from.
        if lateLast { row += itemType == .series ? trailer + startOver : startOver + trailer }
        return row
    }
}

/// The navigation and admin entries at the top of a detail page's More menu
/// (#760): Go to Series and Go to Season for an episode, then Add to Channel
/// for the server's administrators.
enum DetailMenuEntry: Equatable {
    case goToSeries(seriesId: String)
    case goToSeason(seasonId: String, number: Int?)
    case addToChannel(ChannelTarget)

    var title: String {
        switch self {
        case .goToSeries: return String(localized: "Go to Series")
        case .goToSeason(_, let number): return number.map { String(localized: "Go to Season \($0)") } ?? String(localized: "Go to Season")
        case .addToChannel: return String(localized: "Add to Channel")
        }
    }

    var systemImage: String {
        switch self {
        case .goToSeries: return "tv"
        case .goToSeason: return "rectangle.stack"
        case .addToChannel: return "rectangle.stack.badge.plus"
        }
    }

    static func entries(for item: BaseItemDto, canManageChannels: Bool) -> [DetailMenuEntry] {
        var entries: [DetailMenuEntry] = []
        if item.type == .episode {
            if let seriesId = item.seriesId { entries.append(.goToSeries(seriesId: seriesId)) }
            if let seasonId = item.seasonId {
                entries.append(.goToSeason(seasonId: seasonId, number: item.parentIndexNumber))
            }
        }
        if canManageChannels, let target = ChannelTarget(item: item) {
            entries.append(.addToChannel(target))
        }
        return entries
    }
}
