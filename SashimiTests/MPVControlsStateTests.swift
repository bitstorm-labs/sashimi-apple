import XCTest
@testable import Sashimi

final class MPVControlsStateTests: XCTestCase {
    private func state(_ position: Double = 600) -> MPVControlsState {
        MPVControlsState(duration: 3600, position: position)
    }

    func testMenuStepsBackOneLevelAtATime() {
        var s = state()
        _ = s.handle(.select); _ = s.handle(.pan(fraction: 0.5))
        XCTAssertEqual(s.handle(.menu), .none); XCTAssertEqual(s.level, .bar)
        XCTAssertEqual(s.handle(.menu), .none); XCTAssertEqual(s.level, .hidden)
        XCTAssertEqual(s.handle(.menu), .exit)
    }

    func testScrubCommitSeeksToHead() {
        var s = state(); _ = s.handle(.select)
        _ = s.handle(.pan(fraction: 0.5))
        XCTAssertEqual(s.handle(.select), .seek(to: 780)); XCTAssertEqual(s.level, .bar)
    }

    func testScrubCancelLeavesPositionUnchanged() {
        var s = state(); _ = s.handle(.select); _ = s.handle(.pan(fraction: 0.5))
        XCTAssertEqual(s.handle(.menu), .none)
        XCTAssertEqual(s.level, .bar)
        // The cancelled head is gone: the next click toggles play, it does not seek.
        XCTAssertEqual(s.handle(.select), .togglePlayPause)
    }

    func testScrubHeadClamps() {
        var s = state(); _ = s.handle(.select)
        _ = s.handle(.pan(fraction: -5))
        XCTAssertEqual(s.level, .scrubbing(headSeconds: 0))
        _ = s.handle(.pan(fraction: 50))
        XCTAssertEqual(s.level, .scrubbing(headSeconds: 3600))
    }

    func testPanScaleHasSixtySecondFloor() {
        var s = MPVControlsState(duration: 300, position: 100)
        _ = s.handle(.select); _ = s.handle(.pan(fraction: 0.5))
        XCTAssertEqual(s.level, .scrubbing(headSeconds: 130))
    }

    func testHiddenSelectDownPlayPauseShowBar() {
        for input in [MPVControlsState.Input.select, .down, .playPause] {
            var s = state()
            let effect = s.handle(input)
            XCTAssertEqual(s.level, .bar, "\(input)")
            XCTAssertEqual(effect, input == .playPause ? .togglePlayPause : .none, "\(input)")
        }
    }

    func testLeftRightSkipTenSeconds() {
        var hidden = state()
        XCTAssertEqual(hidden.handle(.left), .skip(by: -10))
        XCTAssertEqual(hidden.handle(.right), .skip(by: 10))
        XCTAssertEqual(hidden.level, .hidden)
        var bar = state(); _ = bar.handle(.select)
        XCTAssertEqual(bar.handle(.left), .skip(by: -10))
        XCTAssertEqual(bar.handle(.right), .skip(by: 10))
        XCTAssertEqual(bar.level, .bar)
    }

    func testBarUpEntersTopRow() {
        var s = state(); _ = s.handle(.select)
        XCTAssertEqual(s.handle(.up), .none)
        XCTAssertEqual(s.level, .topRow(open: nil))
    }

    func testIdleHidesBarButNotAnOpenMenuOrScrub() {
        var s = state(); _ = s.handle(.select)
        _ = s.handle(.idle); XCTAssertEqual(s.level, .hidden)
        var row = state(); _ = row.handle(.select); _ = row.handle(.up)
        row.openMenu(.audio)
        _ = row.handle(.idle); XCTAssertEqual(row.level, .topRow(open: .audio))
        var scrub = state(); _ = scrub.handle(.select); _ = scrub.handle(.pan(fraction: 0.1))
        _ = scrub.handle(.idle)
        XCTAssertEqual(scrub.level, .scrubbing(headSeconds: 636))
    }

    func testTopRowMenuClosesBeforeLeavingTheRow() {
        var s = state(); _ = s.handle(.select); _ = s.handle(.up)
        s.openMenu(.audio)
        _ = s.handle(.menu); XCTAssertEqual(s.level, .topRow(open: nil))
        _ = s.handle(.menu); XCTAssertEqual(s.level, .bar)
    }

    func testPickingARowClosesTheMenuOnly() {
        var s = state(); _ = s.handle(.select); _ = s.handle(.up)
        s.openMenu(.speed)
        s.closeMenu(); XCTAssertEqual(s.level, .topRow(open: nil))
        s.closeMenu(); XCTAssertEqual(s.level, .topRow(open: nil))
        _ = s.handle(.down); s.closeMenu(); XCTAssertEqual(s.level, .bar)
    }

    /// Menus open on select only: re-selecting the open tab closes it,
    /// another tab replaces it, a tab with nothing to list opens nothing.
    func testSelectingTabsOpensSwitchesAndCloses() {
        var s = state(); _ = s.handle(.select); _ = s.handle(.up)
        s.selectTab(.audio, hasRows: true); XCTAssertEqual(s.level, .topRow(open: .audio))
        s.selectTab(.speed, hasRows: true); XCTAssertEqual(s.level, .topRow(open: .speed))
        s.selectTab(.speed, hasRows: true); XCTAssertEqual(s.level, .topRow(open: nil))
        s.selectTab(.info, hasRows: false); XCTAssertEqual(s.level, .topRow(open: nil))
        _ = s.handle(.down); s.selectTab(.audio, hasRows: true); XCTAssertEqual(s.level, .bar)
    }

    func testStationsOwnPressesWhileHidden() {
        for input in [MPVControlsState.Input.up, .down, .left, .right, .playPause, .select, .tap, .pan(fraction: 0.2)] {
            var s = state(); s.stationsActive = true
            XCTAssertEqual(s.handle(input), .none, "\(input)")
            XCTAssertEqual(s.level, .hidden, "\(input)")
        }
        var s = state(); s.stationsActive = true
        XCTAssertEqual(s.handle(.menu), .exit)
    }

    /// A station tuned in while the bar was up: the bar goes, so the next
    /// arrow belongs to the station and cannot skip the live channel.
    func testStationsTurningOnHideTheBar() {
        var s = state(); _ = s.handle(.select)
        XCTAssertEqual(s.level, .bar)
        s.stationsActive = true
        XCTAssertEqual(s.level, .hidden)
        XCTAssertEqual(s.handle(.right), .none)
    }

    func testTopRowDownReturnsToBar() {
        var s = state(); _ = s.handle(.select); _ = s.handle(.up)
        XCTAssertEqual(s.handle(.down), .none)
        XCTAssertEqual(s.level, .bar)
        // Back on the bar, so idle hides it again.
        _ = s.handle(.idle); XCTAssertEqual(s.level, .hidden)
    }

    func testTopRowDownWithAMenuOpenStaysInTheMenu() {
        var s = state(); _ = s.handle(.select); _ = s.handle(.up)
        s.openMenu(.audio)
        _ = s.handle(.down)
        XCTAssertEqual(s.level, .topRow(open: .audio))
    }

    /// Apple's player: a light tap brings the controls up, and a tap
    /// while they show changes nothing (no pause, no seek).
    func testTapShowsTheBarAndDoesNothingMore() {
        var s = state()
        XCTAssertEqual(s.handle(.tap), .none)
        XCTAssertEqual(s.level, .bar)
        XCTAssertEqual(s.handle(.tap), .none)
        XCTAssertEqual(s.level, .bar)
    }

    /// A finger moving on the surface with the controls down shows them;
    /// only a later movement scrubs.
    func testPanWhileHiddenShowsTheBarWithoutScrubbing() {
        var s = state()
        XCTAssertEqual(s.handle(.pan(fraction: 0.5)), .none)
        XCTAssertEqual(s.level, .bar)
        _ = s.handle(.pan(fraction: 0.5))
        XCTAssertEqual(s.level, .scrubbing(headSeconds: 600 + 0.5 * 360))
    }

    func testUnknownDurationIgnoresPans() {
        var s = MPVControlsState(duration: 0, position: 120)
        _ = s.handle(.select)
        XCTAssertEqual(s.handle(.pan(fraction: 0.5)), .none)
        XCTAssertEqual(s.level, .bar)
    }

    func testDurationLostMidScrubCommitsNothing() {
        var s = state(); _ = s.handle(.select); _ = s.handle(.pan(fraction: 0.5))
        s.duration = 0
        _ = s.handle(.pan(fraction: 0.5))
        XCTAssertEqual(s.level, .scrubbing(headSeconds: 780))
        XCTAssertEqual(s.handle(.select), .none)
        XCTAssertEqual(s.level, .bar)
    }

    func testBarSelectAndPlayPauseToggle() {
        var s = state(); _ = s.handle(.select)
        XCTAssertEqual(s.handle(.select), .togglePlayPause)
        XCTAssertEqual(s.handle(.playPause), .togglePlayPause)
        XCTAssertEqual(s.level, .bar)
    }

    /// Play/Pause works on the top row and under an open menu, which stay.
    func testPlayPauseTogglesOnTheTopRowAndInAMenu() {
        var s = state(); _ = s.handle(.select); _ = s.handle(.up)
        XCTAssertEqual(s.handle(.playPause), .togglePlayPause)
        XCTAssertEqual(s.level, .topRow(open: nil))
        s.openMenu(.speed)
        XCTAssertEqual(s.handle(.playPause), .togglePlayPause)
        XCTAssertEqual(s.level, .topRow(open: .speed))
    }

    /// Apple TV: Play/Pause mid-scrub commits the head and plays.
    func testPlayPauseWhileScrubbingCommitsAndResumes() {
        var s = state(); _ = s.handle(.select); _ = s.handle(.pan(fraction: 0.5))
        XCTAssertEqual(s.handle(.playPause), .resume(seekingTo: 780))
        XCTAssertEqual(s.level, .bar)
    }

    func testPlayPauseWhileScrubbingWithNoLengthOnlyResumes() {
        var s = state(); _ = s.handle(.select); _ = s.handle(.pan(fraction: 0.5))
        s.duration = 0
        XCTAssertEqual(s.handle(.playPause), .resume(seekingTo: nil))
        XCTAssertEqual(s.level, .bar)
    }

    func testHiddenUpShowsBar() {
        var s = state()
        XCTAssertEqual(s.handle(.up), .none)
        XCTAssertEqual(s.level, .bar)
    }
}
