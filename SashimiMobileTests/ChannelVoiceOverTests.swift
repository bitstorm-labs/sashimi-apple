import SwiftUI
import XCTest
@testable import SashimiMobile

/// #943: the SashimiTV screens on iPhone, iPad and Mac, on screen, read the way
/// VoiceOver reads them, and at larger text.
@MainActor
final class ChannelVoiceOverTests: XCTestCase {
    private var window: UIWindow?
    private var savedServer: String?
    private var said: [String] = []
    private var savedNotifier: StationReminders.Notifier?

    override func setUp() async throws {
        XCTAssertTrue(ScreenReader.isOn, "no way to read the page")
        savedServer = UserDefaults.standard.string(forKey: "serverURL")
        try await OneChannelServer.start()
        savedNotifier = StationReminders.shared.notify
        StationReminders.shared.notify = { _, _ in }
        StationReminders.shared.clearAll()
        // Another test's guide may have told it another time.
        StationReminders.shared.follow(ServerClock())
        Announcement.testObserver = { [weak self] in self?.said.append($0) }
    }

    override func tearDown() async throws {
        Announcement.testObserver = nil
        StationReminders.shared.clearAll()
        if let savedNotifier { StationReminders.shared.notify = savedNotifier }
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        await OneChannelServer.stop(savedServer: savedServer)
    }

    private func show(_ page: some View, size: CGSize = CGSize(width: 1024, height: 1366)) async throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window?.isHidden = true
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        self.window = window
        try await ScreenReader.present(page, in: window)
        return window
    }

    private func element(_ name: String) -> NSObject? {
        window.flatMap { ScreenReader.elements(in: $0).first { $0.accessibilityLabel?.hasPrefix(name) == true } }
    }

    private func labels() -> [String] {
        window.map { ScreenReader.elements(in: $0).compactMap(\.accessibilityLabel) } ?? []
    }

    /// The limit only ends a hang.
    private func wait(_ what: String, until isTrue: () -> Bool) async throws {
        for _ in 0..<600 where !isTrue() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(isTrue(), "\(what): \(labels())")
    }

    private func channelCard() throws -> ChannelCard {
        func utc(_ minutes: Double) -> String { Date().addingTimeInterval(minutes * 60).formatted(.iso8601) }
        func decode<T: Decodable>(_ json: String) throws -> T { try JSONDecoder().decode(T.self, from: Data(json.utf8)) }
        return ChannelCard(
            channel: try decode(#"{"Id":"c1","Name":"Sea TV","TimeZoneId":"UTC","DaypartCount":1}"#),
            nowPlaying: try decode(#"{"ItemId":"m1","StartPositionSeconds":60,"StartUtc":"\#(utc(-1))","EndUtc":"\#(utc(24))"}"#),
            item: try decode(#"{"Id":"m1","Name":"Lighthouse","Type":"Movie","ProductionYear":2019,"Overview":"A long story about a lighthouse and the two people who keep it through a winter of storms, and then some more."}"#),
            nextItem: nil
        )
    }

    // MARK: Home

    func testTheChannelsRowHasAHeadingAndWholeCards() async throws {
        let card = try channelCard()
        let page = try await show(MobileChannelsRow(cards: [card], onTune: { _ in }))
        try await wait("the card") { self.element("Sea TV") != nil }
        XCTAssertEqual(ScreenReader.headings(in: page), ["SashimiTV"])
        let end = ClockTime.time(try XCTUnwrap(card.nowPlaying).endUtc)
        XCTAssertEqual(labels(), ["SashimiTV", "Sea TV, now airing Lighthouse, from 2019, until \(end)"])
    }

    /// The two lines about the programme had thirty points, whatever the size.
    func testTheCardGrowsWithTheText() throws {
        let card = try channelCard()
        func height(_ size: DynamicTypeSize) throws -> CGFloat {
            let view = MobileChannelCard(card: card, width: 300) {}.environment(\.dynamicTypeSize, size)
            return try XCTUnwrap(ImageRenderer(content: view).uiImage).size.height - 300 * 9 / 16
        }
        XCTAssertGreaterThan(try height(.accessibility1), try height(.large) * 1.4)
    }

    // MARK: The guide

    func testTheGuideNamesItsChannelsProgrammesAndDays() async throws {
        let page = try await show(MobileGuideView())
        try await wait("the guide") { self.element("Sea TV, Lighthouse") != nil }
        XCTAssertEqual(ScreenReader.headings(in: page), ["Guide", "Sea TV, Waves all day"])
        XCTAssertEqual(ScreenReader.unnamedButtons(in: page), [])
        XCTAssertEqual(labels().filter { $0.range(of: #"^\d{1,2}:\d\d"#, options: .regularExpression) != nil }, [], "the ruler's times")

        XCTAssertEqual(element("Now")?.accessibilityTraits.contains(.selected), true)
        let day = try XCTUnwrap(GuideJump.chips(now: Date()).first { $0.kind == .day })
        XCTAssertTrue(try XCTUnwrap(element(day.spokenLabel), "\(labels())").accessibilityActivate())
        try await wait("the day is picked") { self.element(day.spokenLabel)?.accessibilityTraits.contains(.selected) == true }
        XCTAssertEqual(element("Now")?.accessibilityTraits.contains(.selected), false)
    }

    func testAReminderIsAnAction() async throws {
        _ = try await show(MobileGuideView())
        try await wait("the guide") { self.element("Sea TV, Harbour") != nil }
        let harbour = try XCTUnwrap(element("Sea TV, Harbour"))
        let action = try XCTUnwrap(harbour.accessibilityCustomActions?.first { $0.name == "Remind Me" })
        XCTAssertEqual(action.actionHandler?(action), true)
        try await wait("it says so") { self.element("Sea TV, Harbour")?.accessibilityLabel?.hasSuffix("Reminder set") == true }
        XCTAssertEqual(said.last, "Reminder set")
        try await wait("the reminders' button counts it") { self.element("Reminders, 1") != nil }
    }

    /// The blocks were 80 points high at every size, for three lines of text.
    func testTheGuidesBlocksGrowWithTheText() async throws {
        var heights: [CGFloat] = []
        for size in [DynamicTypeSize.large, .accessibility1] {
            _ = try await show(MobileGuideView().environment(\.dynamicTypeSize, size))
            try await wait("the guide at \(size)") { (self.element("Sea TV, Lighthouse")?.accessibilityFrame.height ?? 0) > 0 }
            heights.append(try XCTUnwrap(element("Sea TV, Lighthouse")).accessibilityFrame.height)
        }
        XCTAssertGreaterThan(heights[1], heights[0] * 1.4, "\(heights)")
    }

    /// "Guid-e": the date took its room.
    func testTheGuidesTitleStaysOnOneLineInANarrowWindow() async throws {
        StationReminders.shared.toggle(.init(
            channelID: "c1", channelName: "Sea TV", title: "Pier", startsAt: Date().addingTimeInterval(8400)))
        var heights: [CGFloat] = []
        for width in [1024.0, 320] {
            _ = try await show(MobileGuideView().environment(\.dynamicTypeSize, .accessibility1), size: CGSize(width: width, height: 844))
            try await wait("the title at \(width)") { (self.element("Guide")?.accessibilityFrame.height ?? 0) > 0 }
            heights.append(try XCTUnwrap(element("Guide")).accessibilityFrame.height)
        }
        XCTAssertEqual(heights[1], heights[0], accuracy: 1)
    }

    // MARK: Reminders

    func testADueReminderIsSaidAndItsButtonsAreNamed() async throws {
        let reminder = StationReminders.Reminder(
            channelID: "c1", channelName: "Sea TV", title: "Harbour", startsAt: Date().addingTimeInterval(280)
        )
        let page = try await show(MobileReminderBanner(reminder: reminder, onWatch: {}, onDismiss: {}))
        let words = "Harbour, Starts in 5 min on Sea TV"
        try await wait("the banner") { self.said == [words] && !self.labels().isEmpty }
        XCTAssertEqual(labels(), [words, "Watch", "Dismiss reminder"])
        XCTAssertEqual(ScreenReader.unnamedButtons(in: page), [])
    }

    // MARK: The player

    func testTheBannerIsSaidAsItComesUp() async throws {
        let banner = PlayerViewModel.StationBanner(
            channelName: "Sea TV", channelDescription: "Waves", title: "Weather", detail: "S2E4", isNew: false,
            startsAt: nil, endsAt: nil, nextTitle: nil, nextStartsAt: nil, spokenDetail: "Season 2, Episode 4, Rain")
        _ = try await show(MobileStationBannerView(banner: banner))
        let words = "Sea TV, now airing Weather, Season 2, Episode 4, Rain"
        try await wait("the banner") { self.said == [words] && !self.labels().isEmpty }
        XCTAssertEqual(labels(), [words])
    }

    /// It covered the player's buttons and its title, and was cut off at larger
    /// text. It is said all the same: VoiceOver keeps the controls up.
    func testTheBannerWaitsForTheControls() async throws {
        let banner = PlayerViewModel.StationBanner(
            channelName: "Sea TV", channelDescription: nil, title: "Weather", detail: nil, isNew: false,
            startsAt: nil, endsAt: nil, nextTitle: nil, nextStartsAt: nil)
        let words = "Sea TV, now airing Weather"
        _ = try await show(MobileStationBannerOverlay(banner: banner, controlsVisible: true) {})
        try await wait("it is said") { self.said == [words] }
        XCTAssertEqual(labels(), [])
        _ = try await show(MobileStationBannerOverlay(banner: banner, controlsVisible: false) {})
        try await wait("it is on screen") { self.labels() == [words] }
    }

    /// The card covers the whole player, its Close button included: there was
    /// no way out of a break but waiting.
    func testABreakCanBeLeft() async throws {
        var closed = 0
        let card = PlayerViewModel.UpNext(logoURL: nil, channelName: "Sea TV", title: "Harbour", detail: nil, startsAt: Date().addingTimeInterval(90))
        _ = try await show(MobileBreakCard(card: card) { closed += 1 }, size: CGSize(width: 852, height: 393))
        try await wait("the card") { self.element("Sea TV, next: Harbour") != nil }
        XCTAssertTrue(try XCTUnwrap(element("Close")).accessibilityActivate())
        XCTAssertEqual(closed, 1)
    }

    /// The factor was rounded to a pixel: 1.33 at both sizes on an iPhone, 1
    /// and 1.5 on an iPad.
    func testTheBreakCardGrowsWithEachSize() throws {
        let card = PlayerViewModel.UpNext(logoURL: nil, channelName: "Sea TV", title: "Harbour", detail: nil, startsAt: Date().addingTimeInterval(90))
        func width(_ size: DynamicTypeSize) throws -> CGFloat {
            try XCTUnwrap(ImageRenderer(content: UpNextCardView(card: card).environment(\.dynamicTypeSize, size)).uiImage).size.width
        }
        let widths = try [DynamicTypeSize.large, .xxxLarge, .accessibility1].map(width)
        XCTAssertGreaterThan(widths[1], widths[0] * 1.05, "\(widths)")
        XCTAssertGreaterThan(widths[2], widths[1] * 1.03, "\(widths)")
    }

    func testTheChannelButtonsAreNamed() async throws {
        _ = try await show(MobileChannelStepper(onUp: {}, onDown: {}))
        try await wait("the buttons") { self.element("Channel up") != nil }
        XCTAssertEqual(labels(), ["Channel up", "Channel down"])
    }

    /// Up asked for the channel above, on the Apple TV for the one below.
    func testChannelUpIsTheNextOneDownTheGuide() async throws {
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        let vm = PlayerViewModel(client: JellyfinClient(
            serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "t", userId: "u1"
        ))
        vm.stations = try JSONDecoder().decode([VirtualChannel].self, from: Data(#"""
            [{"Id":"c1","Name":"One","TimeZoneId":"UTC","DaypartCount":1},
             {"Id":"c2","Name":"Two","TimeZoneId":"UTC","DaypartCount":1},
             {"Id":"c3","Name":"Three","TimeZoneId":"UTC","DaypartCount":1}]
            """#.utf8))
        vm.channelContext = ChannelPlaybackContext(
            channelID: "c1", startPositionSeconds: 0, endsAt: Date().addingTimeInterval(600), nextItemID: nil)
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"m1","Name":"Lighthouse","Type":"Movie"}"#.utf8))
        _ = try await show(MobilePlayerOverlay(
            viewModel: vm, viewModes: VideoViewModeStore(), pictureInPicture: PictureInPictureModel(),
            item: item, isOffline: false, showsEpisodeNavigation: false, layout: .pad,
            isVisible: .constant(true), playbackSpeed: .constant(1), onInteract: {}, onClose: {},
            fixedSnapshot: PlaybackSnapshot(current: 600, duration: 3600, isPlaying: true, rate: 1)
        ))
        try await wait("the buttons") { self.element("Channel up") != nil }
        // Off air, both others: the first one asked for is the one below.
        XCTAssertTrue(try XCTUnwrap(element("Channel up")).accessibilityActivate())
        func asked() -> [String] { JellyfinRouteStub.recorded.map(\.path).filter { $0.hasSuffix("/NowPlaying") } }
        try await wait("both are asked for") { asked().count == 2 }
        XCTAssertEqual(asked(), ["/VirtualChannels/c2/NowPlaying", "/VirtualChannels/c3/NowPlaying"])
    }

    // MARK: Channel management

    func testALabelIsOneSentence() async throws {
        _ = try await show(List { MobileChannelLabel(logoKey: nil, title: "Cozy Autumn", detail: "Scheduled · 2 dayparts") })
        try await wait("the label") { self.element("Cozy") != nil }
        XCTAssertEqual(labels(), ["Cozy Autumn, Scheduled, 2 dayparts"])
    }

    func testAFailureToLoadIsSaid() async throws {
        _ = try await show(MobileChannelLoadState(isLoading: false, message: "No answer") {})
        try await wait("the failure") { self.said == ["No answer"] }
    }
}
