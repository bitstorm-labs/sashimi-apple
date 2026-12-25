import SwiftUI
import XCTest
#if os(tvOS)
@testable import Sashimi
#else
@testable import SashimiMobile
#endif

/// What Play does before, and once, its episode is known (#1166).
@MainActor
final class PlayChoiceTests: XCTestCase {
    private func item(_ id: String, _ type: String = "Episode", number: Int = 1, season: Int = 1, played: Bool = false) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(
            #"{"Id":"\#(id)","Name":"\#(id)","Type":"\#(type)","SeriesId":"show","IndexNumber":\#(number),"ParentIndexNumber":\#(season),"UserData":{"Played":\#(played)}}"#.utf8
        ))
    }

    func testAPressWaitsForTheEpisodeAndPlaysItOnce() {
        var press = PlayPress()
        XCTAssertEqual(press.press(PlayChoice<String>.finding), .wait)
        XCTAssertEqual(press.settle(PlayChoice<String>.finding), .wait)
        XCTAssertEqual(press.settle(PlayChoice.found("e1")), .play("e1"))
        XCTAssertEqual(press.settle(PlayChoice.found("e2")), .wait, "the press is spent")
    }

    func testAPressOnceTheEpisodeIsKnownPlaysAtOnce() {
        var press = PlayPress()
        XCTAssertEqual(press.press(PlayChoice.found("e1")), .play("e1"))
        XCTAssertFalse(press.isWaiting)
    }

    func testNothingStartsWithoutAPressOrAfterMovingOn() {
        var press = PlayPress()
        XCTAssertEqual(press.settle(PlayChoice.found("e1")), .wait)
        _ = press.press(PlayChoice<String>.finding)
        press.cancel()
        XCTAssertEqual(press.settle(PlayChoice.found("e1")), .wait)
    }

    func testAPressWithNothingToPlaySaysSo() {
        var press = PlayPress()
        _ = press.press(PlayChoice<String>.finding)
        assertTells(press.settle(PlayChoice<String>.nothing))
        XCTAssertFalse(PlayChoice<String>.nothing.offersPlay)
    }

    /// The load fails under an early press: a message, and the next press
    /// starts afresh.
    func testAfterAFailedLoadTheNextPressLooksAgain() {
        var press = PlayPress()
        _ = press.press(PlayChoice<String>.finding)
        assertTells(press.settle(PlayChoice<String>.failed))
        XCTAssertFalse(press.isWaiting)
        XCTAssertTrue(PlayChoice<String>.failed.offersPlay)
        XCTAssertEqual(press.settle(PlayChoice.found("e1")), .wait, "nothing starts without another press")

        XCTAssertEqual(press.press(PlayChoice<String>.failed), .lookAgain)
        XCTAssertEqual(press.settle(PlayChoice.found("e1")), .play("e1"))
    }

    func testTwoEarlyPressesStartOnePlayback() {
        var press = PlayPress()
        let outcomes = [
            press.press(PlayChoice<String>.finding), press.press(PlayChoice<String>.finding),
            press.settle(PlayChoice.found("e1")), press.settle(PlayChoice.found("e1"))
        ]
        XCTAssertEqual(outcomes, [.wait, .wait, .play("e1"), .wait])
    }

    // MARK: On a page

    func testAnEarlyPressPlaysOnceTheEpisodeArrives() async throws {
        let page = PressPageModel()
        let window = try show(page)
        defer { close(window) }
        _ = page.press.press(page.choice)
        _ = page.press.press(page.choice)
        page.choice = .found("e1")
        try await waitUntil("it plays") { page.outcomes.contains(.play("e1")) }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(page.outcomes.filter { $0 == .play("e1") }.count, 1)
    }

    func testNothingStartsAfterBack() async throws {
        try await assertNothingStarts { $0.isOpen = false }
    }

    func testNothingStartsAfterMovingOn() async throws {
        try await assertNothingStarts { $0.hasMovedOn = true }
    }

    private func assertNothingStarts(after leave: (PressPageModel) -> Void) async throws {
        let page = PressPageModel()
        let window = try show(page)
        defer { close(window) }
        _ = page.press.press(page.choice)
        leave(page)
        try await waitUntil("the wait is over") { !page.press.isWaiting }
        page.choice = .found("e1")
        // Back on it, as after a sheet: still nothing.
        page.isOpen = true
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(page.outcomes.contains(.play("e1")))
    }

    // MARK: Looking

    func testASeriesWithoutEpisodesHasNothingToPlay() async throws {
        let client = FakeMediaServerClient(kind: .jellyfin)
        let season = try item("s1", "Season")
        let noSeasons = await PlayChoice.nextEpisode(of: "show", seasons: [], client: client)
        let emptySeason = await PlayChoice.nextEpisode(of: "show", seasons: [season], client: client)
        await client.configure { $0.error = FakeMediaServerClient.Failure() }
        let failed = await PlayChoice.nextEpisode(of: "show", seasons: [season], client: client)
        XCTAssertEqual([noSeasons, emptySeason, failed], [.nothing, .nothing, .failed])
    }

    /// As on Roku and Android: from the first regular episode, not a special.
    func testAFullyWatchedSeriesStartsOver() async throws {
        let client = FakeMediaServerClient(kind: .jellyfin)
        let seasons = [try item("s0", "Season", number: 0), try item("s1", "Season")]
        let special = try item("special", season: 0, played: true)
        let regular = [try item("e1", played: true), try item("e2", number: 2, played: true)]
        await client.configure { $0.episodesBySeason = ["s0": [special], "s1": [special] + regular] }
        let all = await PlayChoice.nextEpisode(of: "show", seasons: seasons, client: client)
        XCTAssertEqual(all.target?.id, "e1")
        let onlySpecials = await PlayChoice.nextEpisode(of: "show", seasons: [seasons[0]], client: client)
        XCTAssertEqual(onlySpecials.target?.id, "special")
    }

    func testTheRowLeadsWithPlayUnlessThereIsNothingToPlay() {
        let row = { DetailRowAction.mainRow(for: .series, hasProgress: false, hasTrailer: false, supportsDownloads: false, offersPlay: $0) }
        XCTAssertEqual(row(true), [.play, .shuffle, .watched, .more])
        XCTAssertEqual(row(false), [.shuffle, .watched, .more])
    }

    func testASeasonLooksForItsEpisodeUntilItIsLoaded() async throws {
        let client = FakeMediaServerClient(kind: .jellyfin)
        let model = SeasonDetailViewModel(season: try item("s1", "Season"), client: client)
        XCTAssertEqual(model.playChoice, .finding)
        await model.load()
        XCTAssertEqual(model.playChoice, .nothing)
        let first = try item("e1")
        await client.configure { $0.episodes = [first] }
        await model.load()
        XCTAssertEqual(model.playChoice.target?.episode.id, "e1")
    }

    func testASeasonThatFailedToLoadIsLookedForAgain() async throws {
        let client = FakeMediaServerClient(kind: .jellyfin)
        await client.configure { $0.error = FakeMediaServerClient.Failure() }
        let model = SeasonDetailViewModel(season: try item("s1", "Season"), client: client)
        await model.load()
        XCTAssertEqual(model.playChoice, .failed)
        await model.load()
        XCTAssertEqual(model.playChoice, .failed, "a second failure is no empty season")

        let first = try item("e1")
        await client.configure { $0.error = nil; $0.episodes = [first]; $0.holds = ["getEpisodes(s1)"] }
        let load = Task { await model.load() }
        while !(await client.isHolding("getEpisodes(s1)")) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.playChoice, .finding)
        await client.release("getEpisodes(s1)")
        await load.value
        XCTAssertEqual(model.playChoice.target?.episode.id, "e1")
    }

    // MARK: Support

    private func assertTells(_ outcome: PlayPress.Outcome<String>, line: UInt = #line) {
        guard case .tell(let message) = outcome else { return XCTFail("\(outcome)", line: line) }
        XCTAssertFalse(message.isEmpty, line: line)
    }

    private func show(_ page: PressPageModel) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: PressPage(model: page))
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    private func close(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<50 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("5 seconds passed before \(what)")
    }
}

@MainActor
private final class PressPageModel: ObservableObject {
    @Published var isOpen = true
    @Published var hasMovedOn = false
    @Published var press = PlayPress()
    @Published var choice: PlayChoice<String> = .finding
    var outcomes: [PlayPress.Outcome<String>] = []
}

/// Wired like the series and season pages.
private struct PressPage: View {
    @ObservedObject var model: PressPageModel

    var body: some View {
        if model.isOpen {
            Text("Page")
                .finishesPlayPress($model.press, when: model.choice, hasMovedOn: model.hasMovedOn) { model.outcomes.append($0) }
        }
    }
}
