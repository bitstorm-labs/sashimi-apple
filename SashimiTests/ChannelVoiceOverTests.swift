import SwiftUI
import XCTest
@testable import Sashimi

/// #943: the SashimiTV screens of the Apple TV app, on screen, read the way
/// VoiceOver reads them.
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

    private func show(_ page: some View) async throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window?.isHidden = true
        let window = UIWindow(windowScene: scene)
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

    // MARK: Home

    func testTheChannelsRowHasAHeadingAndWholeCards() async throws {
        let channel = try JSONDecoder().decode(VirtualChannel.self, from: Data(#"{"Id":"c1","Name":"Sea TV","TimeZoneId":"UTC","DaypartCount":1}"#.utf8))
        let card = ChannelCard(channel: channel, nowPlaying: nil, item: nil, nextItem: nil)
        let page = try await show(ChannelsRow(cards: [card], onTune: { _ in }))
        try await wait("the card") { self.element("Sea TV") != nil }
        XCTAssertEqual(ScreenReader.headings(in: page), ["SashimiTV"])
        XCTAssertEqual(labels(), ["SashimiTV", "Sea TV, off air, Back later"])
    }

    // MARK: The guide

    func testTheGuideNamesItsChannelsProgrammesAndButtons() async throws {
        let page = try await show(GuideView(onTuneStation: { _ in }))
        try await wait("the guide") { self.element("Sea TV, Lighthouse") != nil }

        XCTAssertEqual(ScreenReader.headings(in: page), ["Guide", "Sea TV, Waves all day"])
        XCTAssertEqual(ScreenReader.unnamedButtons(in: page), [])
        XCTAssertEqual(element("Now")?.accessibilityTraits.contains(.selected), true)
        XCTAssertNotNil(element("Earlier, Sea TV"))
        let day = try XCTUnwrap(GuideJump.chips(now: Date()).first { $0.kind == .day })
        let chip = try XCTUnwrap(element(day.spokenLabel), "\(labels())")
        XCTAssertFalse(chip.accessibilityTraits.contains(.selected))

        said = []
        XCTAssertTrue(try XCTUnwrap(element("Later, Sea TV")).accessibilityActivate())
        try await wait("what the row turned to is said") { !self.said.isEmpty }
        XCTAssertEqual(said.count, 1)
        XCTAssertTrue(said[0].hasPrefix("Pier"), "\(said)")

        said = []
        XCTAssertTrue(chip.accessibilityActivate())
        try await wait("the day is picked") { self.element(day.spokenLabel)?.accessibilityTraits.contains(.selected) == true }
        XCTAssertEqual(said, [ClockTime.weekdayTime(day.target, wide: true)])
    }

    /// It was only in the menu behind a long press.
    func testAReminderIsAnAction() async throws {
        _ = try await show(GuideView(onTuneStation: { _ in }))
        try await wait("the guide") { self.element("Sea TV, Harbour") != nil }
        XCTAssertFalse(names(try XCTUnwrap(element("Sea TV, Lighthouse"))).contains("Remind Me"), "it is on already")

        let action = try XCTUnwrap(action("Remind Me", of: try XCTUnwrap(element("Sea TV, Harbour"))))
        XCTAssertEqual(action.actionHandler?(action), true)
        try await wait("it says so") { self.element("Sea TV, Harbour")?.accessibilityLabel?.hasSuffix("Reminder set") == true }
        XCTAssertEqual(said.last, "Reminder set")
        XCTAssertEqual(StationReminders.shared.reminders.map(\.title), ["Harbour"])
        try await wait("the reminders' button counts it") { self.element("Reminders, 1") != nil }
    }

    private func action(_ name: String, of element: NSObject) -> UIAccessibilityCustomAction? {
        element.accessibilityCustomActions?.first { $0.name == name }
    }

    private func names(_ element: NSObject) -> [String] { element.accessibilityCustomActions?.map(\.name) ?? [] }

    // MARK: Reminders

    func testADueReminderIsSaidWithHowToAnswerIt() async throws {
        let reminder = StationReminders.Reminder(
            channelID: "c1", channelName: "Sea TV", title: "Harbour", startsAt: Date().addingTimeInterval(280)
        )
        _ = try await show(ReminderBanner(reminder: reminder))
        try await wait("the banner") { !self.labels().isEmpty && !self.said.isEmpty }
        XCTAssertEqual(labels(), ["Harbour, Starts in 5 min on Sea TV"])
        XCTAssertEqual(said, ["Harbour, Starts in 5 min on Sea TV, Press Play/Pause to watch."])
    }

    func testTheListOfReminders() async throws {
        let start = Date().addingTimeInterval(7200)
        StationReminders.shared.toggle(.init(channelID: "c1", channelName: "Sea TV", title: "Harbour", startsAt: start))
        let page = try await show(RemindersListView())
        try await wait("the reminder") { self.element("Harbour") != nil }
        XCTAssertEqual(ScreenReader.headings(in: page), ["Reminders"])
        XCTAssertEqual(element("Harbour")?.accessibilityLabel, "Harbour, \(ClockTime.weekdayTime(start, wide: true)), Sea TV")
        XCTAssertEqual(element("Harbour")?.accessibilityHint, "Cancel Reminder")
    }

    // MARK: The player

    private func station() throws -> PlayerViewModel {
        let vm = PlayerViewModel(client: JellyfinClient(), reporter: ChannelPlaybackReporter())
        vm.currentItem = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"""
        {"Id":"e4","Name":"Rain","Type":"Episode","SeriesName":"Weather","ParentIndexNumber":2,"IndexNumber":4}
        """#.utf8))
        vm.stations = [try JSONDecoder().decode(VirtualChannel.self, from: Data(#"{"Id":"c1","Name":"Sea TV","TimeZoneId":"UTC","DaypartCount":1}"#.utf8))]
        return vm
    }

    private func watch(_ vm: PlayerViewModel) {
        vm.channelContext = ChannelPlaybackContext(
            channelID: "c1", startPositionSeconds: 0, endsAt: Date().addingTimeInterval(3600), nextItemID: nil)
    }

    /// A channel has no position to swipe along, and nothing on screen to
    /// change it with.
    func testAChannelOnTheMPVScreenOffersWhatTheRemoteDoes() throws {
        let vm = try station()
        let engine = FakePlaybackEngine(kind: .mpv)
        engine.emit { $0.time = 760; $0.duration = 2700; $0.isPlaying = true }
        vm.engine = engine
        watch(vm)
        let host = MPVPlayerViewController(viewModel: vm, onDismiss: {}, idleDelay: .seconds(60))
        host.loadViewIfNeeded()
        host.refresh()
        let bar = host.barAnchor

        XCTAssertEqual(bar.accessibilityLabel, "Sea TV, Weather, Season 2, Episode 4, Rain")
        XCTAssertFalse(bar.accessibilityTraits.contains(.adjustable))
        XCTAssertNil(bar.accessibilityValue)
        bar.accessibilityIncrement()
        XCTAssertEqual(engine.seeks, [])
        XCTAssertEqual(names(bar), ["Channel up", "Channel down", "Guide", "Options", "Pause"])

        var steps: [Int] = []
        host.onStationStep = { steps.append($0) }
        for name in ["Channel up", "Channel down"] {
            let action = try XCTUnwrap(action(name, of: bar))
            XCTAssertEqual(action.actionHandler?(action), true)
        }
        XCTAssertEqual(steps, [1, -1])
    }

    /// The Apple screen has its own controls, except on a channel.
    func testAChannelOnTheAppleScreenIsThereForVoiceOver() throws {
        let vm = try station()
        let container = PlayerContainerVC()
        container.wireStationControls(coordinator: TVPlayerView.Coordinator(onDismiss: {}), model: vm, onExit: {})
        let picture = try XCTUnwrap(container.view.subviews.compactMap { $0 as? StationPictureView }.first)
        XCTAssertFalse(picture.isAccessibilityElement, "AVKit's controls are there")
        watch(vm)
        XCTAssertTrue(picture.isAccessibilityElement)
        XCTAssertEqual(picture.accessibilityLabel, "Sea TV, Weather, Season 2, Episode 4, Rain")
        XCTAssertEqual(names(picture), ["Channel up", "Channel down", "Guide", "Options", "Pause"])
        XCTAssertFalse(picture.isUserInteractionEnabled, "the remote is not its business")
        XCTAssertFalse(picture.canBecomeFocused)
    }

    func testTheBannerIsSaidAsItComesUp() async throws {
        let vm = try station()
        let banner = PlayerViewModel.StationBanner(
            channelName: "Sea TV", channelDescription: "Waves", title: "Weather", detail: "S2E4", isNew: false,
            startsAt: nil, endsAt: nil, nextTitle: nil, nextStartsAt: nil, spokenDetail: "Season 2, Episode 4, Rain")
        vm.stationBanner = banner
        _ = try await show(StationOverlay(viewModel: vm, controlsVisible: false))
        let words = "Sea TV, now airing Weather, Season 2, Episode 4, Rain"
        try await wait("the banner") { self.said == [words] }
        XCTAssertEqual(labels(), [words])
    }

    func testTheChosenTrackIsSaidInWords() {
        XCTAssertEqual(StationOptions.choice("English", isChosen: true, pick: {}).accessibilityLabel, "English, Selected")
        XCTAssertEqual(StationOptions.choice("German", isChosen: false, pick: {}).accessibilityLabel, "German")
    }

    // MARK: Add to Channel and Manage Channels

    func testARowSaysWhatItsMarkShows() async throws {
        let page = try await show(VStack {
            ChannelScreenHeader(title: "Manage", subtitle: nil)
            ChannelSectionTitle(title: "Logo")
            ChannelChoiceRow(logoKey: nil, title: "Added", trailing: .checkmark) {}
            ChannelChoiceRow(logoKey: nil, title: "Ruled", trailing: .viaRule("(via a rule)")) {}
            ChannelChoiceRow(logoKey: nil, title: "Parts", detail: "Scheduled · 2 dayparts", trailing: .chevron) {}
            ChannelChoiceRow(logoKey: nil, title: "Heat", detail: "Movie · 1995", trailing: .remove) {}
        })
        try await wait("the rows") { self.element("Remove") != nil }
        XCTAssertEqual(labels(), ["Manage", "Logo", "Added", "Ruled, (via a rule)", "Parts, Scheduled, 2 dayparts", "Remove Heat, Movie, 1995"])
        XCTAssertEqual(ScreenReader.headings(in: page), ["Manage", "Logo"])
        XCTAssertEqual(ScreenReader.elements(in: page).filter { $0.accessibilityTraits.contains(.selected) }.compactMap(\.accessibilityLabel),
                       ["Added", "Ruled, (via a rule)"])
    }

    func testAFailureToLoadIsSaid() async throws {
        _ = try await show(ChannelLoadState(isLoading: false, message: "No answer") {})
        try await wait("the failure") { self.said == ["No answer"] }
    }
}
