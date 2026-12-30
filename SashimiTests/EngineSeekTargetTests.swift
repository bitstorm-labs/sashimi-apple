import MediaPlayer
import XCTest
@testable import Sashimi

/// When a seek on an engine is over, and until then where the viewer is (#1261).
@MainActor
final class EngineSeekTargetTests: XCTestCase {
    private let engine = FakePlaybackEngine(kind: .mpv)
    private var now = Date(timeIntervalSinceReferenceDate: 0)
    private lazy var vm: PlayerViewModel = {
        let vm = PlayerViewModel(client: JellyfinClient(), reporter: ChannelPlaybackReporter())
        vm.engine = engine
        vm.engineNow = { [weak self] in self?.now ?? Date() }
        return vm
    }()

    private func play(at seconds: Double) {
        engine.emit { $0.time = seconds; $0.duration = 3600; $0.isPlaying = true; $0.hasRenderedFirstFrame = true }
    }

    func testTheTargetIsThePositionUntilTheSeekHasLanded() {
        play(at: 100)
        XCTAssertEqual(vm.seekEngine(to: 110), 110)
        XCTAssertEqual(vm.currentPlaybackSeconds(), 110, "asked for, not started")
        engine.emit { $0.time = 100.1 }
        XCTAssertEqual(vm.currentPlaybackSeconds(), 110, "a time from before the seek")
        engine.emit { $0.time = nil; $0.isSeeking = true }
        XCTAssertEqual(vm.currentPlaybackSeconds(), 110, "seeking")
        engine.emit { $0.isSeeking = false }
        XCTAssertEqual(vm.currentPlaybackSeconds(), 110, "no time yet")
        engine.emit { $0.time = 104 }
        XCTAssertEqual(vm.currentPlaybackSeconds(), 104, "where it landed")
        XCTAssertNil(vm.engineSeekTarget)
    }

    /// Presses while the first seek is under way: its landing is not theirs.
    func testAnEarlierSeekLandingKeepsTheLaterTarget() {
        play(at: 100)
        vm.seekEngine(to: 110)
        engine.emit { $0.time = nil; $0.isSeeking = true }
        vm.seekEngine(to: 120)
        engine.emit { $0.isSeeking = false; $0.playbackRestarts += 1; $0.time = 110 }
        XCTAssertEqual(vm.currentPlaybackSeconds(), 120)
        engine.land(at: 119)
        XCTAssertEqual(vm.currentPlaybackSeconds(), 119)
    }

    /// Forward and back again before the engine has moved: the time from
    /// before both is near the target, and still not a landing.
    func testThereAndBackIsNotOverBeforeItStarts() {
        play(at: 100)
        vm.seekEngine(to: 110)
        vm.seekEngine(to: 100)
        engine.emit { $0.time = 100.1 }
        XCTAssertNotNil(vm.engineSeekTarget)
        engine.land(at: 110)
        XCTAssertEqual(vm.currentPlaybackSeconds(), 100)
        engine.land(at: 100)
        XCTAssertNil(vm.engineSeekTarget)
    }

    func testAQuickSeekWhoseStartIsNeverSeenLands() {
        play(at: 100)
        vm.seekEngine(to: 110)
        engine.emit { $0.playbackRestarts += 1; $0.time = 110.1 }
        XCTAssertNil(vm.engineSeekTarget)
        XCTAssertEqual(vm.currentPlaybackSeconds(), 110.1)
    }

    /// A stream that can't seek plays on, and the position with it.
    func testASeekTheEngineRefusesIsGivenUp() {
        play(at: 100)
        vm.seekEngine(to: 500)
        engine.emit { $0.time = 100.5 }
        now += 1
        engine.emit { $0.time = 101.5 }
        XCTAssertEqual(vm.currentPlaybackSeconds(), 500)
        now += 1
        engine.emit { $0.time = 102.5 }
        XCTAssertEqual(vm.currentPlaybackSeconds(), 102.5)
    }

    /// However long the server takes, it isn't given up while it is under way.
    func testASlowSeekKeepsItsTarget() {
        play(at: 100)
        vm.seekEngine(to: 500)
        engine.emit { $0.time = 100.1 }
        engine.emit { $0.time = nil; $0.isSeeking = true }
        now += 60
        engine.emit { $0.isBuffering = true }
        XCTAssertEqual(vm.currentPlaybackSeconds(), 500)
    }

    func testAFailureKeepsTheTargetAndTheNextEngineDoesNot() {
        play(at: 100)
        vm.seekEngine(to: 500)
        now += 60
        engine.emit { $0.failure = .playbackError("gone") }
        engine.emit { $0.time = 100 }
        XCTAssertEqual(vm.currentPlaybackSeconds(), 500)
        vm.engine = FakePlaybackEngine(kind: .mpv)
        XCTAssertNil(vm.engineSeekTarget)
        XCTAssertNil(vm.currentPlaybackSeconds())
    }

    func testTheTargetIsClampedToTheTitle() {
        play(at: 3595)
        XCTAssertEqual(vm.seekEngine(to: 3605), 3600)
        XCTAssertEqual(vm.currentPlaybackSeconds(), 3600)
        XCTAssertEqual(vm.seekEngine(to: -5), 0)
        XCTAssertNil(vm.seekEngine(to: .nan))
        engine.emit { $0.duration = nil }
        XCTAssertEqual(vm.seekEngine(to: 9000), 9000)
        XCTAssertEqual(engine.seeks, [3600, 0, 9000])
    }

    /// The Remote app's and the lock screen's skip.
    func testRemoteSkipsAddUp() {
        XCTAssertEqual(vm.skipEngine(by: 15), .commandFailed, "nothing is known before the first frame")
        play(at: 100)
        XCTAssertEqual(vm.skipEngine(by: 15), .success)
        XCTAssertEqual(vm.skipEngine(by: 15), .success)
        engine.emit { $0.time = nil; $0.isSeeking = true }
        XCTAssertEqual(vm.skipEngine(by: -15), .success)
        XCTAssertEqual(engine.seeks, [115, 130, 115])
    }

    /// The bar can be scrubbed as soon as the length is known.
    func testAScrubBeforeTheFirstFrameReplacesTheResumePoint() {
        engine.emit { $0.duration = 3600 }
        vm.pendingResumeTicks = 24_000_000_000
        vm.seekEngine(to: 3000)
        XCTAssertEqual(vm.livePositionTicks(), 30_000_000_000)
        // The load's own start is not the scrub's landing.
        engine.emit { $0.hasRenderedFirstFrame = true; $0.playbackRestarts += 1; $0.time = 2400 }
        XCTAssertEqual(vm.livePositionTicks(), 30_000_000_000)
    }
}
