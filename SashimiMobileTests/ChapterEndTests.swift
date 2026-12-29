import XCTest
@testable import SashimiMobile

/// The chapters offered are ones the title has: going to one past its end
/// would end it, and mark it as watched.
@MainActor
final class ChapterEndTests: XCTestCase {
    private func item(minutes: Int?) throws -> BaseItemDto {
        let runTime = minutes.map { ",\"RunTimeTicks\":\($0 * 600_000_000)" } ?? ""
        let chapters = [0, 10, 30, 45].map { "{\"StartPositionTicks\":\($0 * 600_000_000)}" }.joined(separator: ",")
        return try JSONDecoder().decode(
            BaseItemDto.self, from: Data(#"{"Id":"1","Name":"Film","Type":"Movie","Chapters":[\#(chapters)]\#(runTime)}"#.utf8))
    }

    func testAChapterPastTheEndIsNotOffered() throws {
        XCTAssertEqual(try item(minutes: 30).playerChapters.map(\.startSeconds), [0, 600])
        XCTAssertEqual(try item(minutes: 31).playerChapters.map(\.startSeconds), [0, 600, 1_800])
        XCTAssertEqual(try item(minutes: nil).playerChapters.count, 4, "nothing to go by")
    }

    /// A download, or another version, can be shorter than the title.
    func testNorIsOnePastTheEndOfTheFile() throws {
        let chapters = try item(minutes: nil).playerChapters
        func offered(_ duration: Double) -> [Double] {
            PlayerScrubber(snapshot: PlaybackSnapshot(current: 0, duration: duration, isPlaying: false, rate: 1), chapters: chapters) { _ in }
                .chapters.map(\.startSeconds)
        }
        XCTAssertEqual(offered(1_800), [0, 600])
        XCTAssertEqual(offered(0).count, 4, "not known yet")
    }
}
