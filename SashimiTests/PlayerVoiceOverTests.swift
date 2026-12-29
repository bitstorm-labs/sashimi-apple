import AVFoundation
import SwiftUI
import XCTest
@testable import Sashimi

/// #943: the Apple TV player as VoiceOver meets it. AVKit's own controls are
/// the system's.
@MainActor
final class PlayerVoiceOverTests: XCTestCase {
    private var engine: FakePlaybackEngine!
    private var vm: PlayerViewModel!
    private var said: [String] = []
    private var window: UIWindow?

    override func setUp() async throws {
        engine = FakePlaybackEngine(kind: .mpv)
        engine.emit { $0.time = 760; $0.duration = 2700; $0.isPlaying = true }
        vm = PlayerViewModel(client: JellyfinClient(), reporter: ChannelPlaybackReporter())
        vm.engine = engine
        vm.currentItem = try episode(4, "Rain")
        Announcement.testObserver = { [weak self] in self?.said.append($0) }
    }

    override func tearDown() async throws {
        Announcement.testObserver = nil
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private func episode(_ number: Int, _ name: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data("""
        {"Id":"e\(number)","Name":"\(name)","Type":"Episode","SeriesName":"Weather","SeriesId":"s1","ParentIndexNumber":2,"IndexNumber":\(number)}
        """.utf8))
    }

    private func host(idle: Duration = .seconds(60)) -> MPVPlayerViewController {
        let host = MPVPlayerViewController(viewModel: vm, onDismiss: {}, idleDelay: idle)
        host.loadViewIfNeeded()
        host.refresh()
        return host
    }

    func testThePictureSaysTheTitleAndThePosition() {
        let host = host(), bar = host.barAnchor
        XCTAssertTrue(bar.isAccessibilityElement)
        XCTAssertTrue(bar.accessibilityTraits.contains(.adjustable))
        XCTAssertEqual(bar.accessibilityLabel, "Weather, Season 2, Episode 4, Rain, Playback position")
        XCTAssertEqual(bar.accessibilityValue, "12 minutes, 40 seconds of 45 minutes")
    }

    func testSwipesMoveThePositionAndAddUp() {
        let host = host(), bar = host.barAnchor
        bar.accessibilityIncrement()
        engine.emit { $0.time = nil; $0.isSeeking = true }
        bar.accessibilityIncrement()
        XCTAssertEqual(engine.seeks, [770, 780])
    }

    func testWithNoKnownLengthASwipeGoesNowhere() {
        engine.emit { $0.duration = nil }
        let host = host(), bar = host.barAnchor
        XCTAssertEqual(bar.accessibilityValue, "12 minutes, 40 seconds")
        bar.accessibilityIncrement()
        bar.accessibilityDecrement()
        XCTAssertEqual(engine.seeks, [])
        XCTAssertEqual(host.controlsLevel, .hidden)
    }

    func testTheControlsStayWhileVoiceOverIsOn() async throws {
        for isOn in [true, false] {
            let host = host(idle: .milliseconds(50))
            host.voiceOverIsOn = { isOn }
            host.send(.up)
            XCTAssertEqual(host.controlsLevel, .bar)
            if isOn {
                try await Task.sleep(for: .milliseconds(500))
                XCTAssertEqual(host.controlsLevel, .bar)
            } else {
                for _ in 0..<600 where host.controlsLevel == .bar { try await Task.sleep(for: .milliseconds(50)) }
                XCTAssertEqual(host.controlsLevel, .hidden)
            }
        }
    }

    /// Swiping up on the bar moves the position, so the way to the buttons is
    /// an action.
    func testTheButtonsAreOfferedAsAnAction() throws {
        let host = host()
        let action = try XCTUnwrap(host.barAnchor.accessibilityCustomActions?.first)
        XCTAssertEqual(action.name, "Show Playback Controls")
        XCTAssertEqual(action.actionHandler?(action), true)
        guard case .topRow = host.controlsLevel else { return XCTFail("\(host.controlsLevel)") }
    }

    func testThePlayButtonSaysWhatItDoes() throws {
        let row = EpisodeNavigationViewController()
        row.loadViewIfNeeded()
        row.update(state: vm.transitionState, showEpisodeNavigationControls: true, player: AVPlayer())
        func buttons(_ view: UIView) -> [UIButton] { ((view as? UIButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons) }
        let names = buttons(row.view).compactMap(\.accessibilityLabel)
        XCTAssertTrue(names.contains("Play"), "\(names)")
        XCTAssertFalse(names.contains("Play/Pause"), "\(names)")
    }

    /// Focus lands on Play, which names the next episode; what has no such
    /// button is said.
    func testTheEndOfASeriesIsSaid() async throws {
        XCTAssertTrue(ScreenReader.isOn)
        for next in [try episode(5, "Snow"), nil] {
            let decision = EpisodeUpNext.decide(.init(
                finishedItem: try episode(4, "Rain"), lookupStatus: next == nil ? .unavailable : .available, nextEpisode: next,
                autoPlayNextEpisode: true, isOffline: false, isPictureInPicture: false, now: Date()
            ))
            guard case .showUpNext(let upNext) = decision else { return XCTFail("\(decision)") }
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            self.window = window
            try await ScreenReader.present(
                EpisodeUpNextScreen(upNext: upNext, imageURLs: { _, _ in [] }, onPlay: {}, onSkip: {}, onCancel: {}, onReplay: {}, onDone: {}),
                in: window
            )
            // The limit only ends a hang.
            func isShown() -> Bool { next == nil ? !said.isEmpty : !ScreenReader.elements(in: window).isEmpty }
            for _ in 0..<600 where !isShown() { try await Task.sleep(for: .milliseconds(50)) }
            window.isHidden = true
            XCTAssertEqual(said.count, next == nil ? 1 : 0, "\(said)")
        }
    }
}
