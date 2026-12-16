import XCTest
@testable import Sashimi

final class MPVTransportTextTests: XCTestCase {
    func testRemainingUsesMinusSign() { XCTAssertEqual(MPVTransportText.remaining(position: 3552, duration: 9412), "−1:37:40") }

    func testElapsed() { XCTAssertEqual(MPVTransportText.elapsed(3552), "59:12"); XCTAssertEqual(MPVTransportText.elapsed(3723), "1:02:03") }

    func testChapterTicks() {
        XCTAssertEqual(MPVTransportText.chapterFractions([.init(title: nil, startSeconds: 0), .init(title: "B", startSeconds: 900),
            .init(title: "C", startSeconds: 4000)], duration: 3600), [0.25])
    }

    /// Mockup 2's label under the bar: "Chapter N · Title", 1-based.
    func testChapterLabelAtTheHead() {
        let chapters: [EngineChapter] = [
            .init(title: "Opening", startSeconds: 30), .init(title: "  ", startSeconds: 600),
            .init(title: "The Beetles", startSeconds: 1_200)
        ]
        XCTAssertNil(MPVTransportText.chapterLabel(at: 10, chapters: chapters), "before the first chapter")
        XCTAssertEqual(MPVTransportText.chapterLabel(at: 30, chapters: chapters), "Chapter 1 · Opening")
        XCTAssertEqual(MPVTransportText.chapterLabel(at: 900, chapters: chapters), "Chapter 2", "blank title: number only")
        XCTAssertEqual(MPVTransportText.chapterLabel(at: 5_000, chapters: chapters), "Chapter 3 · The Beetles")
        XCTAssertEqual(MPVTransportText.chapterLabel(at: 0, chapters: [.init(title: nil, startSeconds: 0)]), "Chapter 1")
        XCTAssertNil(MPVTransportText.chapterLabel(at: 10, chapters: []))
    }

    // MARK: - Edges

    func testElapsedOfGarbageIsZero() {
        XCTAssertEqual(MPVTransportText.elapsed(-5), "0:00")
        XCTAssertEqual(MPVTransportText.elapsed(.nan), "0:00")
        XCTAssertEqual(MPVTransportText.elapsed(.infinity), "0:00")
    }

    func testRemainingNeverGoesBelowZero() {
        XCTAssertEqual(MPVTransportText.remaining(position: 100, duration: 90), "−0:00")
    }

    func testNoChapterTicksWithoutADuration() {
        XCTAssertEqual(MPVTransportText.chapterFractions([.init(title: "B", startSeconds: 900)], duration: 0), [])
    }

    // MARK: - Title lines

    func testEpisodeTitleIsSeriesThenNumbersAndName() {
        let lines = MPVTransportText.titleLines(for: Self.item(type: .episode, name: "Pilot", series: "Severance", season: 2, episode: 5))
        XCTAssertEqual(lines.title, "Severance")
        XCTAssertEqual(lines.subtitle, "S2 · E5 · Pilot")
    }

    func testMovieHasNoSubtitle() {
        let lines = MPVTransportText.titleLines(for: Self.item(type: .movie, name: "Project Hail Mary"))
        XCTAssertEqual(lines.title, "Project Hail Mary")
        XCTAssertNil(lines.subtitle)
    }

    /// Pinchflat's season is an upload year and its episode a counter: never shown as S/E.
    func testYouTubeEpisodeDropsTheNumbers() {
        let lines = MPVTransportText.titleLines(for: Self.item(type: .episode, name: "Upload", series: "Channel", season: 2024, episode: 20240315))
        XCTAssertEqual(lines.title, "Channel")
        XCTAssertEqual(lines.subtitle, "Upload")
    }

    static func item(type: ItemType, name: String, series: String? = nil, season: Int? = nil, episode: Int? = nil) -> BaseItemDto {
        BaseItemDto(
            id: "item-1", name: name, type: type, seriesName: series, seriesId: series == nil ? nil : "series-1",
            seasonId: nil, parentId: nil, indexNumber: episode, parentIndexNumber: season, overview: nil,
            runTimeTicks: nil, userData: nil, imageTags: nil, backdropImageTags: nil,
            parentBackdropImageTags: nil, primaryImageAspectRatio: nil, mediaType: nil,
            libraryName: nil, productionYear: nil, communityRating: nil, officialRating: nil,
            genres: nil, taglines: nil, people: nil, criticRating: nil, premiereDate: nil, chapters: nil,
            path: nil, remoteTrailers: nil, localTrailerCount: nil, mediaStreams: nil
        )
    }

    func testLabelSitsCentredUnderTheHeadInsideTheBar() {
        XCTAssertEqual(MPVTransportText.labelOffset(headX: 500, labelWidth: 100, barWidth: 1000), 450)
        XCTAssertEqual(MPVTransportText.labelOffset(headX: 10, labelWidth: 100, barWidth: 1000), 0)
        XCTAssertEqual(MPVTransportText.labelOffset(headX: 990, labelWidth: 100, barWidth: 1000), 900)
        XCTAssertEqual(MPVTransportText.labelOffset(headX: 50, labelWidth: 200, barWidth: 100), 0)
    }
}
