import AVFoundation
import SwiftUI
import XCTest
@testable import SashimiMobile

/// Leaving the app while the video is on an AirPlay receiver (#1204): the real
/// player view on a real file. The receiver and the app's phase are switches.
@MainActor
final class AirPlayBackgroundTests: XCTestCase {
    private var file = URL(fileURLWithPath: "/")

    override func setUp() async throws {
        try await super.setUp()
        file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        try await SilentRecording.write(to: file, seconds: 60, languages: ["eng"])
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: file)
        try await super.tearDown()
    }

    func testTheVideoOnTheTVGoesOnUntilAirPlayEnds() async throws {
        let play = try await present(isOnReceiver: true)
        play.shown.phase = .background
        try await wait("the app is seen leaving") { play.vm.airPlay.playsWithoutTheApp || !play.shown.isPresented }
        XCTAssertTrue(play.shown.isPresented, "leaving the app stopped the TV")
        let before = play.reporter.progressReports
        try await wait("progress is still reported") { play.reporter.progressReports > before }
        XCTAssertEqual(play.vm.playbackIsPaused(), false)
        XCTAssertEqual(play.reporter.stoppedReports, 0)

        play.route.isOnReceiver = false
        play.route.port = nil
        try await wait("the player closes") { !play.shown.isPresented }
        XCTAssertGreaterThan(play.reporter.stoppedReports, 0, "the position is saved")
    }

    func testBackInTheAppTheEndOfAirPlayDoesNotCloseThePlayer() async throws {
        let play = try await present(isOnReceiver: true)
        play.shown.phase = .background
        try await wait("the app is seen leaving") { play.vm.airPlay.playsWithoutTheApp || !play.shown.isPresented }
        play.shown.phase = .active
        try await wait("the app is seen coming back") { !play.vm.airPlay.playsWithoutTheApp }
        play.route.isOnReceiver = false
        play.route.port = nil
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(play.shown.isPresented)
    }

    func testWithoutAirPlayLeavingStillStops() async throws {
        let play = try await present(isOnReceiver: false)
        play.shown.phase = .background
        try await wait("the player closes") { !play.shown.isPresented }
        XCTAssertFalse(play.vm.airPlay.playsWithoutTheApp)
    }

    // MARK: Helpers

    private struct Play {
        let vm: PlayerViewModel
        let route: Route
        let shown: Shown
        let reporter: CountingReporter
    }

    private final class Route {
        var isOnReceiver = false
        var port: AirPlayRoute?
    }

    private final class Shown: ObservableObject {
        @Published var isPresented = false
        @Published var phase = ScenePhase.active
    }

    private struct Presenter: View {
        @ObservedObject var shown: Shown
        let item: BaseItemDto
        let viewModel: PlayerViewModel
        var body: some View {
            Text("under").fullScreenCover(isPresented: $shown.isPresented) {
                MobilePlayerView(item: item, viewModel: viewModel).environment(\.scenePhase, shown.phase)
            }
        }
    }

    private func present(isOnReceiver: Bool) async throws -> Play {
        let item = try JSONDecoder().decode(
            BaseItemDto.self, from: Data(#"{"Id":"tv","Name":"Movie","Type":"Movie","RunTimeTicks":600000000}"#.utf8)
        )
        let source = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
        {"Id":"tv","Container":"mov","SupportsDirectPlay":true,"MediaStreams":[
          {"Type":"Video","Index":0,"Width":1920,"Height":1080,"VideoRangeType":"SDR"},
          {"Type":"Audio","Index":1,"Language":"eng","DisplayTitle":"English","IsDefault":true}]}
        """#.utf8))
        let (client, url, reporter, route, shown) = (FakeMediaServerClient(kind: .jellyfin), file, CountingReporter(), Route(), Shown())
        await client.configure {
            $0.items = ["tv": item]
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "direct")
            $0.playbackURL = url
        }
        (route.isOnReceiver, route.port) = (isOnReceiver, isOnReceiver ? AirPlayRoute(id: "aa:bb-airplay", name: "Den") : nil)
        let vm = PlayerViewModel(client: client, reporter: reporter)
        vm.airPlay.pollInterval = .milliseconds(100)
        vm.airPlay.isShowing = { $0 != nil && route.isOnReceiver }
        vm.airPlay.route = { route.port }
        vm.airPlay.takesFullStream = { true }

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Presenter(shown: shown, item: item, viewModel: vm))
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            await vm.beginStop().value
            window.isHidden = true
        }
        shown.isPresented = true
        try await wait("the video plays") { vm.isPlayerReady && vm.playbackIsPaused() == false && !vm.isLoading }
        return Play(vm: vm, route: route, shown: shown, reporter: reporter)
    }

    // XCTestCase offers its methods to Objective-C, which can't take this one.
    @nonobjc private func wait(_ what: String, until done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < end {
            if done() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("never: \(what)")
    }
}

@MainActor
private final class CountingReporter: PlayerPlaybackReporting {
    var progressReports = 0
    var stoppedReports = 0
    func reset() {}
    func prepareStopped(itemID: String, positionTicks: Int64, playSessionID: String?) { stoppedReports += 1 }
    func start(itemID: String, positionTicks: Int64, playSessionID: String?, playMethod: String) async {}
    func progress(itemID: String, positionTicks: Int64, isPaused: Bool, playSessionID: String?) async { progressReports += 1 }
    func stopped(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
    func completed(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
}
