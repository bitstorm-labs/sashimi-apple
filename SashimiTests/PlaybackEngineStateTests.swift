import Combine
import XCTest
@testable import Sashimi

@MainActor final class PlaybackEngineStateTests: XCTestCase {
    func testFakeRepublishesStateAndPausedIsNotPlaying() {
        let engine = FakePlaybackEngine(kind: .mpv)
        var seen: [Double?] = []
        let sub = engine.statePublisher.sink { seen.append($0.time) }
        engine.emit { $0.time = 12; $0.isPlaying = true }
        XCTAssertEqual(seen, [nil, 12])
        XCTAssertFalse(engine.state.isPaused)
        sub.cancel()
    }
}
