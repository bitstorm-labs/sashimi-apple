import Foundation

/// A season's episodes arriving on a series page. Season chips can be tapped
/// faster than the server answers: tap Season 3 then Season 2, and 3's
/// episodes may land last. Only the season still selected may fill the list.
enum SeasonEpisodesLoad {
    static func applies(loadedSeasonID: String, selectedSeasonID: String?) -> Bool {
        loadedSeasonID == selectedSeasonID
    }
}
