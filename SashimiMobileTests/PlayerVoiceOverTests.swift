import AVFoundation
import SwiftUI
import XCTest
@testable import SashimiMobile

/// #943: the iPhone, iPad and Mac player, on screen, read the way VoiceOver
/// reads it.
@MainActor
final class PlayerVoiceOverTests: XCTestCase {
    private var window: UIWindow?
    private var said: [String] = []

    override func setUp() async throws {
        XCTAssertTrue(ScreenReader.isOn, "no way to read the player")
        Announcement.testObserver = { [weak self] in self?.said.append($0) }
    }

    override func tearDown() async throws {
        Announcement.testObserver = nil
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private let intro = MediaSegmentDto(id: "i", type: .intro, startSeconds: 590, endSeconds: 660)

    private func episode(_ id: String = "e4", number: Int = 4, name: String = "Rain") throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data("""
        {"Id":"\(id)","Name":"\(name)","Type":"Episode","SeriesName":"Weather","SeriesId":"s1","ParentIndexNumber":2,
         "IndexNumber":\(number),"RunTimeTicks":36000000000}
        """.utf8))
    }

    @discardableResult
    private func show(_ page: some View, size: CGSize = CGSize(width: 852, height: 393)) async throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window?.isHidden = true
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        self.window = window
        try await ScreenReader.present(page, in: window)
        return window
    }

    private func controls(_ viewModel: PlayerViewModel, _ layout: MobilePlayerOverlayLayout) throws -> some View {
        MobilePlayerOverlay(
            viewModel: viewModel, viewModes: VideoViewModeStore(), pictureInPicture: PictureInPictureModel(),
            item: try episode(), isOffline: false, showsEpisodeNavigation: true, layout: layout,
            isVisible: .constant(true), playbackSpeed: .constant(1.5), onInteract: {}, onClose: {},
            fixedSnapshot: PlaybackSnapshot(current: 600, duration: 3600, isPlaying: true, rate: 1),
            fixedClock: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    private func element(_ name: String) -> NSObject? {
        window.flatMap { ScreenReader.elements(in: $0).first { $0.accessibilityLabel == name } }
    }

    /// The limit only ends a hang.
    private func wait(_ what: String, until isTrue: () -> Bool) async throws {
        for _ in 0..<600 where !isTrue() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(isTrue(), what)
    }

    /// A gesture goes to the element VoiceOver is on, then to what it is in.
    private func perform(_ gesture: (NSObject) -> Bool, from start: NSObject) -> Bool {
        var target: NSObject? = start
        while let current = target {
            if gesture(current) { return true }
            // SwiftUI's elements have a container without being a UIAccessibilityElement.
            let hasContainer = current.responds(to: #selector(getter: UIAccessibilityElement.accessibilityContainer))
            target = (hasContainer ? current.value(forKey: "accessibilityContainer") as? NSObject : nil) ?? (current as? UIView)?.superview
        }
        return false
    }

    // MARK: The controls

    func testTheControlsAreNamedAndReadInOrder() async throws {
        for (kind, layout) in [(ServerKind.jellyfin, MobilePlayerOverlayLayout.phone), (.plex, .pad)] {
            let viewModel = PlayerViewModel(client: FakeMediaServerClient(kind: kind))
            (viewModel.currentSegment, viewModel.showingSkipButton) = (intro, true)
            let size = layout == .pad ? CGSize(width: 1194, height: 834) : CGSize(width: 852, height: 393)
            let page = try await show(try controls(viewModel, layout), size: size)
            try await wait("the controls") { self.element("Playback position") != nil && self.element("Skip Intro") != nil }

            XCTAssertEqual(ScreenReader.unnamedButtons(in: page), [], "\(layout)")
            let read = ScreenReader.elements(in: page).compactMap(\.accessibilityLabel)
            let order = ["Season 2, Episode 4, Rain", "Previous Episode", "Skip Backward 10 Seconds", "Pause", "Skip Forward 10 Seconds",
                         "Next Episode", "Skip Intro", "Subtitles", "Playback position", "Hide Playback Controls"]
            XCTAssertEqual(read.filter(order.contains), order, "\(layout): \(read)")
            XCTAssertEqual(read.last, "Hide Playback Controls", "it covers the whole picture: \(read)")
            XCTAssertFalse(read.contains("·"), "\(read)")
        }
    }

    func testThePillsSayWhatIsChosen() async throws {
        let viewModel = PlayerViewModel(client: FakeMediaServerClient(kind: .jellyfin))
        viewModel.subtitleTracks = [
            SubtitleTrackOption(id: "off", displayName: "Off", languageCode: nil, index: -1, isOffOption: true),
            SubtitleTrackOption(id: "s2", displayName: "English", languageCode: "eng", index: 2, isOffOption: false)
        ]
        viewModel.audioTracks = [AudioTrackOption(id: "a1", displayName: "Japanese", languageCode: "jpn", index: 1)]
        viewModel.selectedAudioTrackId = "a1"
        try await show(try controls(viewModel, .phone))
        try await wait("no subtitles") { self.element("Subtitles")?.accessibilityValue == "Off" }
        viewModel.selectedSubtitleTrackId = "s2"
        try await wait("the subtitles chosen") { self.element("Subtitles")?.accessibilityValue == "English" }
        XCTAssertEqual(element("Audio")?.accessibilityValue, "Japanese")
        XCTAssertEqual(element("Playback Speed")?.accessibilityValue, "1.5×")
        XCTAssertEqual(element("View Mode")?.accessibilityValue, "Normal")
    }

    // MARK: The position

    func testQuickSwipesOnTheBarAddUp() async throws {
        var seeks: [Double] = []
        try await show(PlayerScrubber(snapshot: PlaybackSnapshot(current: 605, duration: 3600, isPlaying: true, rate: 1)) { seeks.append($0) })
        try await wait("the bar, in whole minutes") { self.element("Playback position")?.accessibilityValue == "10 minutes of 1 hour" }
        let bar = try XCTUnwrap(element("Playback position"))
        XCTAssertTrue(bar.accessibilityTraits.contains(.adjustable))
        bar.accessibilityIncrement()
        try await wait("where the swipe went") { self.element("Playback position")?.accessibilityValue?.contains("15 seconds") == true }
        element("Playback position")?.accessibilityIncrement()
        try await wait("the second seek") { seeks.count == 2 }
        element("Playback position")?.accessibilityDecrement()
        try await wait("the third seek") { seeks.count == 3 }
        XCTAssertEqual(seeks, [615, 625, 615])
    }

    func testWithNoKnownLengthASwipeGoesNowhere() async throws {
        var seeks: [Double] = []
        try await show(PlayerScrubber(snapshot: PlaybackSnapshot(current: 605, duration: 0, isPlaying: true, rate: 1)) { seeks.append($0) })
        try await wait("the bar") { self.element("Playback position") != nil }
        element("Playback position")?.accessibilityIncrement()
        element("Playback position")?.accessibilityDecrement()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(seeks, [])
        XCTAssertEqual(element("Playback position")?.accessibilityValue, "10 minutes")
    }

    func testAnAdjustmentEndsWhereThePlayerLands() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        func at(_ seconds: Double, playing: Bool = true) -> PlaybackSnapshot {
            PlaybackSnapshot(current: seconds, duration: 3600, isPlaying: playing, rate: 1)
        }
        let swipe = try XCTUnwrap(ScrubberAdjustment.after(nil, by: 10, from: at(100), now: start))
        XCTAssertEqual(swipe.target, 110)
        XCTAssertEqual(ScrubberAdjustment.after(swipe, by: 10, from: at(100), now: start)?.target, 120, "not there yet")
        let landed = try XCTUnwrap(swipe.following(110.4, now: start))
        XCTAssertEqual(ScrubberAdjustment.after(landed, by: 10, from: at(130), now: start)?.target, 140, "there: on from where it plays")

        let lost = try XCTUnwrap(ScrubberAdjustment.after(nil, by: 10, from: at(100), now: start))
        XCTAssertEqual(ScrubberAdjustment.after(lost, by: 10, from: at(300), now: start.addingTimeInterval(11))?.target, 310)
        XCTAssertEqual(ScrubberAdjustment.after(nil, by: 10, from: at(3595), now: start)?.target, 3600)
        XCTAssertEqual(ScrubberAdjustment.after(nil, by: -10, from: at(4), now: start)?.target, 0)
        XCTAssertNil(ScrubberAdjustment.after(nil, by: 10, from: PlaybackSnapshot(current: 100, duration: 0, isPlaying: true, rate: 1)))
    }

    /// It stayed at the swipe's place for that minute, wherever playback was.
    func testALandedSwipeLetsGoOfThePosition() throws {
        func value(_ seconds: Double, after swipe: ScrubberAdjustment?) -> String {
            ScrubberAdjustment.spokenPosition(PlaybackSnapshot(current: seconds, duration: 2700, isPlaying: true, rate: 1), after: swipe)
        }
        let swipe = try XCTUnwrap(ScrubberAdjustment.after(nil, by: 10, from: PlaybackSnapshot(current: 625, duration: 2700, isPlaying: true, rate: 1)))
        XCTAssertEqual(value(625, after: swipe), "10 minutes, 35 seconds of 45 minutes", "on its way")
        let landed = try XCTUnwrap(swipe.following(635))
        XCTAssertEqual(value(650, after: landed), "10 minutes, 35 seconds of 45 minutes", "no chatter as it plays on")
        XCTAssertEqual(value(661, after: landed), "11 minutes of 45 minutes")
        XCTAssertEqual(value(605, after: landed), "10 minutes of 45 minutes", "skipped back")
        XCTAssertNil(landed.following(661))
        XCTAssertNil(landed.following(605))
        XCTAssertNil(swipe.following(625, now: Date().addingTimeInterval(11)), "it never landed")
    }

    func testASwipeEndsWithItsTitle() async throws {
        let model = ScrubberModel()
        try await show(ScrubberHost(model: model))
        try await wait("the bar") { self.element("Playback position")?.accessibilityValue == "10 minutes of 1 hour" }
        element("Playback position")?.accessibilityIncrement()
        try await wait("the swipe") { self.element("Playback position")?.accessibilityValue == "10 minutes, 15 seconds of 1 hour" }
        model.itemID = "e5"
        try await wait("the next title's own place") { self.element("Playback position")?.accessibilityValue == "10 minutes of 1 hour" }
    }

    /// The value is read out whenever it changes.
    func testTheTimeIsNotReadOutAsItPlays() {
        func value(_ seconds: Double, playing: Bool) -> String {
            ScrubberAdjustment.spokenPosition(PlaybackSnapshot(current: seconds, duration: 2700, isPlaying: playing, rate: 1), after: nil)
        }
        XCTAssertEqual(Set((60..<120).map { value(Double($0), playing: true) }).count, 1)
        XCTAssertNotEqual(value(60, playing: false), value(61, playing: false), "paused, it is exact")
    }

    // MARK: Gestures

    func testGoBackClosesThePlayer() async throws {
        let shown = Shown()
        let item = try episode()
        let window = try await show(Presenter(shown: shown, item: item))
        hideOnceUncovered(window) { shown.isPresented = false }
        shown.isPresented = true
        try await wait("the player is up") {
            let player = window.rootViewController?.presentedViewController
            return player != nil && player?.isBeingPresented == false && self.element("Close") != nil
        }
        XCTAssertTrue(perform({ $0.accessibilityPerformEscape() }, from: try XCTUnwrap(element("Close"))))
        try await wait("the player closes") { !shown.isPresented }
    }

    func testATwoFingerDoubleTapPlaysAndPauses() async throws {
        let viewModel = PlayerViewModel(client: FakeMediaServerClient(kind: .jellyfin))
        viewModel.player = AVPlayer()
        var revealed = 0
        let controls = try controls(viewModel, .phone)
        try await show(controls.modifier(PlayerVoiceOver(viewModel: viewModel, onClose: {}, revealControls: { revealed += 1 })))
        try await wait("the controls") { self.element("Pause") != nil }
        let button = try XCTUnwrap(element("Pause"))
        XCTAssertEqual(viewModel.playbackIsPaused(), true)
        XCTAssertTrue(perform({ $0.accessibilityPerformMagicTap() }, from: button))
        try await wait("it plays") { viewModel.playbackIsPaused() == false }
        XCTAssertTrue(perform({ $0.accessibilityPerformMagicTap() }, from: button))
        try await wait("it pauses") { viewModel.playbackIsPaused() == true }

        NotificationCenter.default.post(name: UIAccessibility.voiceOverStatusDidChangeNotification, object: nil)
        try await wait("VoiceOver brings the controls up") { revealed == 1 }
    }

    // MARK: Said once

    func testSkipIntroIsSaidOnceAsItAppears() async throws {
        let viewModel = PlayerViewModel(client: FakeMediaServerClient(kind: .jellyfin))
        try await show(try controls(viewModel, .phone))
        XCTAssertEqual(said, [])
        (viewModel.currentSegment, viewModel.showingSkipButton) = (intro, true)
        try await wait("it is said") { !self.said.isEmpty }
        // Its countdown and the controls redraw every half second.
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(said, ["Skip Intro"])
        XCTAssertNotNil(element("Skip Intro"), "without the time left, which changes every second")
    }

    func testANoticeIsSaidOnce() {
        let viewModel = PlayerViewModel(client: FakeMediaServerClient(kind: .plex))
        viewModel.showPlaybackNotice("Lowering quality", duration: nil)
        viewModel.showPlaybackNotice("Lowering quality", duration: nil)
        viewModel.showPlaybackNotice("Couldn't load subtitles", duration: nil)
        XCTAssertEqual(said, ["Lowering quality", "Couldn't load subtitles"])
    }

    func testAFailureIsSaid() async throws {
        let viewModel = PlayerViewModel(client: FakeMediaServerClient(kind: .jellyfin))
        try await show(MobilePlayerLoadingView(viewModel: viewModel, layout: .phone, onRetry: {}, onClose: {}))
        viewModel.errorMessage = "The server can't be reached."
        viewModel.isLoading = false
        try await wait("it is said") { !self.said.isEmpty }
        XCTAssertEqual(said, ["The server can't be reached."])
    }

    func testUpNextIsSaidOnceForEachEpisode() async throws {
        let model = UpNextModel(try upNext(try episode("e5", number: 5, name: "Snow")))
        let page = try await show(UpNextHost(model: model))
        try await wait("the card is said") { !self.said.isEmpty }
        let first = try XCTUnwrap(said.first)
        XCTAssertTrue(first.hasSuffix("Weather, Season 2, Episode 5, Snow"), first)
        try await wait("Play says which") {
            ScreenReader.elements(in: page).contains { $0.accessibilityLabel?.contains("Season 2, Episode 5, Snow") == true && $0.accessibilityTraits.contains(.button) }
        }
        XCTAssertEqual(ScreenReader.unnamedButtons(in: page), [])

        model.upNext.resolveFollowing(try episode("e6", number: 6, name: "Hail"), after: "e5")
        XCTAssertTrue(model.upNext.skip(at: Date()))
        try await wait("the next one is said") { self.said.count > 1 }
        model.upNext.cancel()
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(said.count, 2, "\(said)")
        XCTAssertTrue(said[1].hasSuffix("Weather, Season 2, Episode 6, Hail"), said[1])
    }

    private func upNext(_ next: BaseItemDto) throws -> EpisodeUpNext {
        let decision = EpisodeUpNext.decide(.init(
            finishedItem: try episode(), lookupStatus: .available, nextEpisode: next, autoPlayNextEpisode: true,
            isOffline: false, isPictureInPicture: false, now: Date()
        ))
        guard case .showUpNext(let upNext) = decision else { throw CancellationError() }
        return upNext
    }

    // MARK: Text size

    func testTheSeriesNameFollowsTheTextSize() {
        func height(_ size: DynamicTypeSize) -> CGFloat {
            let name = Text("Weather").modifier(PlayerSeriesNameFont(size: 14))
            return UIHostingController(rootView: name.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: 400, height: 400)).height
        }
        let fixed = UIHostingController(rootView: Text("Weather").font(.system(size: 14, weight: .semibold)))
            .sizeThatFits(in: CGSize(width: 400, height: 400)).height
        XCTAssertEqual(height(.large), fixed, accuracy: 0.1, "the usual size is unchanged")
        XCTAssertEqual(height(.xSmall), fixed, accuracy: 0.1, "never below it")
        XCTAssertGreaterThan(height(.accessibility1), fixed + 4)
    }
}

private final class Shown: ObservableObject { @Published var isPresented = false }

private struct Presenter: View {
    @ObservedObject var shown: Shown
    let item: BaseItemDto
    var body: some View {
        Text("under").fullScreenCover(isPresented: $shown.isPresented) { MobilePlayerView(item: item) }
    }
}

private final class ScrubberModel: ObservableObject { @Published var itemID = "e4" }

private struct ScrubberHost: View {
    @ObservedObject var model: ScrubberModel
    var body: some View {
        PlayerScrubber(snapshot: PlaybackSnapshot(current: 605, duration: 3600, isPlaying: true, rate: 1), itemID: model.itemID) { _ in }
    }
}

private final class UpNextModel: ObservableObject {
    @Published var upNext: EpisodeUpNext
    init(_ upNext: EpisodeUpNext) { self.upNext = upNext }
}

private struct UpNextHost: View {
    @ObservedObject var model: UpNextModel
    var body: some View {
        EpisodeUpNextScreen(upNext: model.upNext, imageURLs: { _, _ in [] }, onPlay: {}, onSkip: {}, onCancel: {}, onReplay: {}, onDone: {})
    }
}
