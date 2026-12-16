import MediaPlayer
import XCTest
@testable import Sashimi

/// mpv on Apple TV: nothing installs system play/pause for it the way
/// AVPlayerViewController does for AVPlayer, so the view model must, and
/// must take its handlers off again when AVPlayer takes over.
@MainActor
final class EngineRemoteCommandsTests: XCTestCase {
    private let url = URL(fileURLWithPath: "/e1")

    private func start(_ vm: PlayerViewModel, _ engine: FakePlaybackEngine) {
        vm.startEngine(
            engine,
            url: url,
            headers: [:],
            generation: PlayerViewModel.PlaybackGeneration(itemID: "e1", attempt: vm.playbackAttempt)
        )
    }

    func testStartingAnEngineInstallsSystemPlayPause() {
        let vm = PlayerViewModel()
        start(vm, FakePlaybackEngine(kind: .mpv))
        XCTAssertTrue(vm.engineRemoteCommandsInstalled)
        XCTAssertTrue(MPRemoteCommandCenter.shared().togglePlayPauseCommand.isEnabled)
    }

    func testFallingBackToAVPlayerRemovesThem() {
        let vm = PlayerViewModel()
        start(vm, FakePlaybackEngine(kind: .mpv))
        vm.retireEngine()
        XCTAssertFalse(vm.engineRemoteCommandsInstalled)
    }

    func testAReloadKeepsThemForTheNextEngine() {
        let vm = PlayerViewModel()
        start(vm, FakePlaybackEngine(kind: .mpv))
        vm.retireEngine(forReload: true)
        XCTAssertTrue(vm.engineRemoteCommandsInstalled)
    }
}
