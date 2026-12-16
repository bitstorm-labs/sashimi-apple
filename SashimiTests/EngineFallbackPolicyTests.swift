import XCTest
@testable import Sashimi

/// When an mpv failure retries mpv and when it falls back to AVPlayer
/// (mpv plan 1, Task 7).
final class EngineFallbackPolicyTests: XCTestCase {
    func testPolicy() {
        var p = EngineFallbackPolicy()
        XCTAssertEqual(p.decide(.loadFailed("x")), .fallBackToAVPlayer); XCTAssertTrue(p.fellBack)
        p = .init(); p.recordPlaying(29); XCTAssertEqual(p.decide(.error("x")), .fallBackToAVPlayer)
        p = .init(); p.recordPlaying(31); XCTAssertEqual(p.decide(.error("x")), .retryMPV); p.noteRetryStarted()
        p.recordPlaying(300); XCTAssertEqual(p.decide(.error("y")), .fallBackToAVPlayer)
        p = .init(); XCTAssertEqual(p.decide(.noAudioOrVideo), .fallBackToAVPlayer)
    }

    func testRetryResetsPlayedSecondsAndIsNotAFallback() {
        var p = EngineFallbackPolicy()
        p.recordPlaying(20)
        p.recordPlaying(15)
        XCTAssertEqual(p.playedSeconds, 35)
        XCTAssertEqual(p.decide(.error("x")), .retryMPV)
        XCTAssertTrue(p.mpvRetried)
        XCTAssertFalse(p.fellBack)
        p.noteRetryStarted()
        XCTAssertEqual(p.playedSeconds, 0)
    }

    func testNegativeOrNonFiniteIntervalsAreIgnored() {
        var p = EngineFallbackPolicy()
        p.recordPlaying(-5)
        p.recordPlaying(.nan)
        p.recordPlaying(.infinity)
        XCTAssertEqual(p.playedSeconds, 0)
    }
}
