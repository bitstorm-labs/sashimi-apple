import XCTest
@testable import Sashimi

/// A playing channel goes by the server's clock, also on a device whose own is
/// a minute off (#1201).
@MainActor
final class StationClockTests: XCTestCase {
    private static let server = Date(timeIntervalSince1970: 1_800_000_000)
    /// How long the player waited, and what it showed meanwhile.
    @MainActor
    private final class Waits {
        weak var player: PlayerViewModel?
        var seconds: [TimeInterval] = []
        var cards: [PlayerViewModel.UpNext?] = []

        func note(_ time: TimeInterval) {
            seconds.append(time)
            cards.append(player?.upNext)
        }
    }
    private let waits = Waits()

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        super.tearDown()
    }

    /// A player on channel c1, on a device `isAhead` seconds ahead. It doesn't
    /// wait, it notes how long it would have.
    private func player(deviceIsAhead isAhead: TimeInterval, breakUntil: Date? = nil) throws -> PlayerViewModel {
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "t", userId: "u1")
        let vm = PlayerViewModel(client: client, reporter: ChannelPlaybackReporter())
        let now = Self.server.addingTimeInterval(isAhead)
        vm.stationTime.now = { now }
        waits.player = vm
        vm.stationTime.sleep = { [waits] in await waits.note($0) }
        vm.channelContext = ChannelPlaybackContext(
            channelID: "c1", startPositionSeconds: 0, endsAt: Self.server.addingTimeInterval(3600), nextItemID: nil, breakUntil: breakUntil)
        return vm
    }

    private func item(_ id: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"\#(id)","Name":"Lighthouse","Type":"Movie"}"#.utf8))
    }

    private func answerGuide(endsIn: TimeInterval = 1200) {
        JellyfinRouteStub.routes["GET /VirtualChannels/Guide"] = (200, ServerClockTests.guideJSON(at: Self.server, endsIn: endsIn))
    }

    // MARK: The card in a break

    /// Ninety seconds to the start on the server.
    private func loadInABreak(deviceIsAhead isAhead: TimeInterval) async throws {
        answerGuide()
        let start = Self.server.addingTimeInterval(90)
        let vm = try player(deviceIsAhead: isAhead, breakUntil: start)

        await vm.loadMedia(item: try item("i2"))

        XCTAssertEqual(waits.seconds, [90])
        let card = try XCTUnwrap(waits.cards.first ?? nil, "no card while it waits")
        XCTAssertEqual(card.startsAt, start)
        XCTAssertEqual(card.clock.time(at: Self.server.addingTimeInterval(isAhead)), Self.server, "it counts down by another clock")
        XCTAssertNil(vm.upNext)
        await vm.stop(reason: .userStop)
    }

    func testTheBreakCardOfADeviceBehindEndsAsTheProgrammeStarts() async throws {
        try await loadInABreak(deviceIsAhead: -60)
    }

    func testTheBreakCardOfADeviceAheadStaysUntilTheProgrammeStarts() async throws {
        try await loadInABreak(deviceIsAhead: 120)
    }

    // MARK: The end of a programme

    private func nowPlaying(_ item: String, startedAgo: TimeInterval, endsIn: TimeInterval, isBreak: Bool = false) -> String {
        func utc(_ seconds: TimeInterval) -> String { Self.server.addingTimeInterval(seconds).formatted(.iso8601) }
        return """
            {"ItemId":"\(item)","StartPositionSeconds":\(isBreak ? 0 : startedAgo),"StartUtc":"\(utc(-startedAgo))",
             "EndUtc":"\(utc(endsIn))","IsBreak":\(isBreak)}
            """
    }

    /// The server has two seconds of the programme left, a device a minute
    /// behind would wait twenty.
    func testTheWaitAtTheEndIsWhatTheServerHasLeft() async throws {
        JellyfinRouteStub.sequences["GET /VirtualChannels/c1/NowPlaying"] = [
            (200, nowPlaying("i1", startedAgo: 600, endsIn: 2)), (404, "")
        ]
        let vm = try player(deviceIsAhead: -60)
        vm.currentItem = try item("i1")

        await vm.rollToNextChannelProgramme(attempt: vm.playbackAttempt)

        XCTAssertEqual(waits.seconds, [3])
        XCTAssertTrue(vm.playbackEnded, "off air after it")
    }

    /// The same title again after the break: it is over all the same.
    func testABreakIsPastTheEnd() async throws {
        JellyfinRouteStub.routes["GET /VirtualChannels/c1/NowPlaying"] = (200, nowPlaying("i1", startedAgo: -300, endsIn: 900, isBreak: true))
        let vm = try player(deviceIsAhead: 0)
        vm.currentItem = try item("i1")

        await vm.rollToNextChannelProgramme(attempt: vm.playbackAttempt)

        XCTAssertEqual(waits.seconds, [])
    }

    // MARK: The banner

    /// Twenty seconds before the end by the server's clock, forty after it by
    /// the device's.
    func testTheBannerNamesWhatIsOnTheServer() async throws {
        answerGuide(endsIn: 20)
        let vm = try player(deviceIsAhead: 60)

        await vm.announceStation()

        let banner = try XCTUnwrap(vm.stationBanner)
        XCTAssertEqual(banner.title, "Lighthouse")
        XCTAssertEqual(banner.nextTitle, "Harbour")
        XCTAssertEqual(banner.clock.time(at: Self.server.addingTimeInterval(60)), Self.server)
    }
}
