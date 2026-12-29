import SwiftUI
import XCTest
@testable import Sashimi

/// A series' logo on Apple TV: no box while it loads or when there is none, and
/// nothing below it moves (#1146). On the real series page and the player's bar.
@MainActor
final class SeriesLogoBoxTests: XCTestCase {
    private var stage: LogoStage!
    private let path = UUID().uuidString
    private var savedServer: String?

    override func setUp() async throws {
        stage = LogoStage()
        savedServer = UserDefaults.standard.string(forKey: "serverURL")
        UserDefaults.standard.set("http://logo.stub", forKey: "serverURL")
        PageStubServer.reset()
        JellyfinClient.testURLProtocolClasses = [PageStubServer.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        await JellyfinClient.shared.configure(
            serverURL: try XCTUnwrap(URL(string: "http://logo.stub")), accessToken: "t", userId: "u1"
        )
    }

    override func tearDown() async throws {
        stage.close()
        PageStubServer.release()
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.clearCredentials()
        await JellyfinClient.shared.remakeSessionsForTesting()
        UserDefaults.standard.set(savedServer, forKey: "serverURL")
    }

    // MARK: - Series page

    func testASlowLogoLeavesNoBox() async throws {
        try open()
        let seen = try await watch(seconds: 4) {}
        XCTAssertFalse(seen.box)
        XCTAssertEqual(seen.titleTops.count, 1, "\(seen.titleTops)")
    }

    func testAMissingLogoLeavesNoBoxAndMovesNothing() async throws {
        try open()
        let seen = try await watch(seconds: 2) { self.stage.loader.fail(status: 404) }
        XCTAssertFalse(seen.box)
        XCTAssertEqual(seen.titleTops.count, 1, "\(seen.titleTops)")
    }

    /// The first visit finds out from the full item, with the space already
    /// held; the next one knows.
    func testASeriesKnownToHaveNoLogoHoldsNoSpace() async throws {
        PageStubServer.hold(json(#","ImageTags":{}"#), for: path)
        PageStubServer.release()
        try open()
        let first = try await watch(seconds: 2) {}
        XCTAssertEqual(first.titleTops.count, 1, "\(first.titleTops)")

        try open()
        let next = try await watch(seconds: 1) {}
        XCTAssertFalse(next.box)
        XCTAssertEqual(next.titleTops.count, 1, "\(next.titleTops)")
        XCTAssertLessThan(try XCTUnwrap(next.titleTops.first), try XCTUnwrap(first.titleTops.first) - 100)
    }

    func testALogoShowsWithoutMovingTheTitle() async throws {
        let logo = try XCTUnwrap(LogoStage.logoData)
        try open()
        let seen = try await watch(seconds: 2) { self.stage.loader.finish(with: logo) }
        XCTAssertTrue(stage.showsLogo)
        XCTAssertTrue(seen.box, "the logo is where a box is looked for")
        XCTAssertEqual(seen.titleTops.count, 1, "\(seen.titleTops)")
    }

    // MARK: - Player

    /// The series' name is nowhere else in the bar, which is up for seconds.
    func testThePlayersBarSoonNamesASeriesWhoseLogoIsSlow() async throws {
        try showBar()
        let shown = ContinuousClock.now
        // Timed to the start of the look that found it: reading a TV's screen
        // back takes long on a busy machine, and nothing changes meanwhile.
        var looked = shown
        try await waitUntil("the name shows") {
            looked = .now
            return self.stage.showsTitle
        }
        XCTAssertLessThan(looked - shown, .milliseconds(2500))
    }

    func testThePlayersBarNamesASeriesWithoutALogo() async throws {
        try showBar()
        try await waitUntil("the name shows") {
            self.stage.loader.fail(status: 404)
            return self.stage.showsTitle
        }
    }

    // MARK: - Helpers

    /// The name is red squares, to be found on screen.
    private func json(_ more: String) -> String {
        #"{"Id":"\#(path)","Name":"🟥🟥🟥🟥","Type":"Series"\#(more)}"#
    }

    private func item(_ json: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(json.utf8))
    }

    private func open() throws {
        try stage.show(MediaDetailView(item: try item(json(""))), size: CGSize(width: 1920, height: 1080))
    }

    private func showBar() throws {
        let episode = try item(
            #"{"Id":"e","Name":"Two","Type":"Episode","SeriesId":"\#(path)","SeriesName":"🟥🟥🟥🟥","ParentIndexNumber":1,"IndexNumber":2}"#
        )
        let bar = TVPlayerTopInfoBar(viewModel: PlayerViewModel(), item: episode, finishesAt: nil, now: Date(), playing: PlayingBadges())
        try stage.show(VStack { bar; Spacer() }.background(Color.black), size: CGSize(width: 1920, height: 1080))
    }

    /// Every height the title was at, and whether anything was ever drawn above it.
    private func watch(seconds: Int, _ step: () -> Void) async throws -> (box: Bool, titleTops: Set<Int>) {
        try await waitUntil("the title shows") { self.stage.showsTitle }
        var box = false
        var tops: Set<Int> = []
        for _ in 0..<(seconds * 5) {
            step()
            if let screen = stage.screen(), let top = titleTop(screen) {
                tops.insert(top)
                box = box || isDrawnOn(screen, above: top)
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        return (box, tops)
    }

    private func titleTop(_ screen: (width: Int, height: Int, pixels: [UInt8])) -> Int? {
        (0..<screen.height).first { y in
            stride(from: 0, to: 640, by: 2).filter { x in
                let start = (y * screen.width + x) * 4
                return screen.pixels[start] > 180 && screen.pixels[start + 1] < 110 && screen.pixels[start + 2] < 110
            }.count > 10
        }
    }

    /// The logo's place, compared with the bare margin beside it. The page's
    /// picture starts further right.
    private func isDrawnOn(_ screen: (width: Int, height: Int, pixels: [UInt8]), above top: Int) -> Bool {
        // Every row: the old box was a bar only some ten points high.
        let rows = (0..<max(0, top - 10)).filter { y in
            [80, 200, 350].contains { x in
                (0..<3).contains { channel in
                    let margin = Int(screen.pixels[(y * screen.width + 20) * 4 + channel])
                    let place = Int(screen.pixels[(y * screen.width + x) * 4 + channel])
                    return abs(margin - place) > 8
                }
            }
        }
        return rows.count > 3
    }
}
