import XCTest
@testable import Sashimi

@MainActor final class MPVEngineSmokeTests: XCTestCase {
    func testFactoryMakesMPVOnTVOSAndNothingForAVFoundation() throws {
        XCTAssertTrue(PlaybackEngineFactory.isMPVAvailable)
        XCTAssertNil(PlaybackEngineFactory.makeEngine(.avFoundation))
        let engine = try XCTUnwrap(PlaybackEngineFactory.makeEngine(.mpv))
        XCTAssertEqual(engine.kind, .mpv); XCTAssertNil(engine.state.time)
        engine.stop(); engine.stop()      // idempotent, no crash
    }
}
