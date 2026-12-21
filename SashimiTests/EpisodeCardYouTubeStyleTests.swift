import XCTest
@testable import Sashimi

/// A YouTube channel hides S#:E# wherever it was opened from, not only from
/// Home and Library.
final class EpisodeCardYouTubeStyleTests: XCTestCase {
    private func episode(path: String?) throws -> BaseItemDto {
        let pathJSON = path.map { #","Path":"\#($0)""# } ?? ""
        let json = #"{"Id":"e1","Name":"Ep","Type":"Episode","ParentIndexNumber":1,"IndexNumber":2\#(pathJSON)}"#
        return try JSONDecoder().decode(BaseItemDto.self, from: Data(json.utf8))
    }

    func testAChannelOpenedFromSearchIsToldByItsPath() throws {
        XCTAssertTrue(EpisodeCard.showsYouTubeStyle(forced: false, episode: try episode(path: "/media/YouTube/Chan/ep.mkv")))
    }

    func testTheOpeningLibraryStillForcesIt() throws {
        XCTAssertTrue(EpisodeCard.showsYouTubeStyle(forced: true, episode: try episode(path: nil)))
    }

    func testOrdinaryTelevisionKeepsItsNumbers() throws {
        XCTAssertFalse(EpisodeCard.showsYouTubeStyle(forced: false, episode: try episode(path: "/media/TV/Show/s01e02.mkv")))
    }
}
