import AVKit
import XCTest
@testable import Sashimi

/// Who has the remote while the Skip pill shows on Apple's player (#971).
/// Before, the pill kept it with the transport bar up: the bar's controls
/// were out of reach, Play/Pause couldn't resume and Menu left the player.
/// A first fix gave the controls the remote whenever the bar showed, and
/// Select then paused instead of skipping when AVKit put the bar up by
/// itself at the start of playback.
@MainActor
final class SkipPillFocusTests: XCTestCase {
    private func showing(bar: Bool, byViewer: Bool = true) -> SkipPillFocus {
        var focus = SkipPillFocus()
        focus.pillShows = true
        focus.barChanged(visible: bar, byViewer: byViewer)
        return focus
    }

    func testPillHasTheRemoteUnlessTheViewerBroughtTheBarUp() {
        XCTAssertTrue(showing(bar: false).pillOwnsFocus)
        XCTAssertFalse(showing(bar: true).pillOwnsFocus)
        XCTAssertTrue(showing(bar: true, byViewer: false).pillOwnsFocus, "AVKit's own bar at playback start")
        XCTAssertFalse(SkipPillFocus().pillOwnsFocus)
    }

    func testUpReachesThePillAndDownGoesBack() {
        var focus = showing(bar: true)
        focus.moveFailed(.left)
        XCTAssertFalse(focus.pillOwnsFocus)
        focus.moveFailed(.up)
        XCTAssertTrue(focus.pillOwnsFocus)
        focus.moveFailed(.right)
        XCTAssertTrue(focus.pillOwnsFocus)
        focus.moveFailed(.down)
        XCTAssertFalse(focus.pillOwnsFocus)
    }

    func testDownFromThePillReachesAnAutomaticBar() {
        var focus = showing(bar: true, byViewer: false)
        focus.moveFailed(.down)
        XCTAssertFalse(focus.pillOwnsFocus)
    }

    func testMenuOnThePillStepsBackOnlyWithTheBarUp() {
        XCTAssertFalse(showing(bar: false).takesMenu, "Menu leaves the player as before")
        var focus = showing(bar: true)
        XCTAssertFalse(focus.takesMenu, "AVKit's own Menu hides the bar")
        focus.moveFailed(.up)
        XCTAssertTrue(focus.takesMenu)
        focus.handBackToControls()
        XCTAssertFalse(focus.pillOwnsFocus)
    }

    /// Focus on the pill is outside AVKit's controller, bar up or down, so
    /// the screen must take Play/Pause whenever the pill has it.
    func testPlayPauseIsTakenWheneverThePillHasTheRemote() {
        XCTAssertTrue(showing(bar: false).takesPlayPause)
        XCTAssertTrue(showing(bar: true, byViewer: false).takesPlayPause, "Pill focused with AVKit's own bar up")
        var picked = showing(bar: true)
        picked.moveFailed(.up)
        XCTAssertTrue(picked.takesPlayPause, "Pill picked with the viewer's bar up")
        XCTAssertFalse(showing(bar: true).takesPlayPause, "AVKit's controls have it")
        XCTAssertFalse(SkipPillFocus().takesPlayPause)
    }

    /// A pause from the pill can make AVKit show its bar; that press must
    /// not count as the viewer asking for the bar, or it takes the remote.
    func testPillPlayPauseIsNotViewerInput() {
        XCTAssertFalse(showing(bar: false).countsAsViewerInput(.playPause))
        XCTAssertTrue(showing(bar: false).countsAsViewerInput(.select))
        XCTAssertTrue(showing(bar: true).countsAsViewerInput(.playPause), "AVKit's controls had it")
        XCTAssertTrue(SkipPillFocus().countsAsViewerInput(.playPause))
    }

    /// Play/Pause on the pill sets the opposite of the state at the press,
    /// and puts it back if something else also acted on the same press.
    func testPillPlayPauseLandsOnTheOppositeStateOnce() {
        let container = PlayerContainerVC()
        var paused = false
        var sets: [Bool] = []
        container.skipPillIsPaused = { paused }
        container.skipPillSetPaused = { paused = $0; sets.append($0) }

        container.skipPillPlayPausePressed()
        XCTAssertTrue(paused)
        // Something else toggles on the same press.
        paused = false
        container.settleSkipPillPlayPause(target: true)
        XCTAssertTrue(paused, "Ends where the viewer asked")
        XCTAssertEqual(sets, [true, true])

        // Nothing else acted: no second call.
        container.skipPillPlayPausePressed()
        container.settleSkipPillPlayPause(target: false)
        XCTAssertFalse(paused)
        XCTAssertEqual(sets, [true, true, false])
    }

    func testPillPlayPauseWithoutAPlayerDoesNothing() {
        let container = PlayerContainerVC()
        var sets = 0
        container.skipPillSetPaused = { _ in sets += 1 }
        container.skipPillPlayPausePressed()
        XCTAssertEqual(sets, 0)
    }

    func testThePickIsForgottenWhenTheBarOrPillGoes() {
        var focus = showing(bar: true)
        focus.moveFailed(.up)
        focus.barChanged(visible: false, byViewer: false)
        XCTAssertTrue(focus.pillOwnsFocus)
        focus.barChanged(visible: true, byViewer: true)
        XCTAssertFalse(focus.pillOwnsFocus)
        focus.moveFailed(.up)
        focus.pillShows = false
        XCTAssertFalse(focus.pillOwnsFocus)
        focus.moveFailed(.up)
        XCTAssertFalse(focus.pillOwnsFocus, "No pill, nothing to reach")
    }

    func testARepeatedBarReportKeepsThePick() {
        var focus = showing(bar: true)
        focus.moveFailed(.up)
        focus.barChanged(visible: true, byViewer: true)
        XCTAssertTrue(focus.pillOwnsFocus)
    }

    func testOnlyRecentInputCountsAsTheViewers() {
        XCTAssertFalse(SkipPillFocus.isViewerInput(lastInput: nil, now: 100))
        XCTAssertTrue(SkipPillFocus.isViewerInput(lastInput: 99.8, now: 100))
        XCTAssertFalse(SkipPillFocus.isViewerInput(lastInput: 95, now: 100))
        XCTAssertFalse(SkipPillFocus.isViewerInput(lastInput: 101, now: 100))
    }

    func testOnlyAFullScreenItemIsAVKitsProgressItem() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        XCTAssertTrue(SkipPillFocus.isFullScreen(screen, in: screen))
        XCTAssertTrue(SkipPillFocus.isFullScreen(screen.insetBy(dx: 60, dy: 60), in: screen))
        XCTAssertFalse(SkipPillFocus.isFullScreen(CGRect(x: 1700, y: 800, width: 80, height: 80), in: screen), "A round button")
        XCTAssertFalse(SkipPillFocus.isFullScreen(CGRect(x: 80, y: 900, width: 1760, height: 60), in: screen), "A bar-shaped item")
        XCTAssertFalse(SkipPillFocus.isFullScreen(screen, in: .zero))
    }

    /// The real container and coordinator: AVKit showing its bar by itself
    /// leaves the remote on the pill; a bar the viewer asked for hands it to
    /// the controls.
    func testContainerFollowsTheRules() {
        let container = PlayerContainerVC()
        let skip = SkipButtonViewController()
        let player = AVPlayerViewController()
        container.skipVC = skip
        container.playerVC = player
        container.installSkipPillFocus()
        skip.view.isHidden = false
        container.updateSkipPillFocus { $0.pillShows = true }
        XCTAssertTrue(container.preferredFocusEnvironments.first === skip.view)

        container.transportBarWillChange(visible: true)
        XCTAssertTrue(container.preferredFocusEnvironments.first === skip.view, "No input: AVKit's own bar")
        container.transportBarWillChange(visible: false)

        container.updateSkipPillFocus { $0.barChanged(visible: true, byViewer: true) }
        XCTAssertTrue(container.preferredFocusEnvironments.first === player)
        container.updateSkipPillFocus { $0.barChanged(visible: false, byViewer: false) }
        XCTAssertTrue(container.preferredFocusEnvironments.first === skip.view)

        skip.view.isHidden = true
        container.updateSkipPillFocus { $0.pillShows = false }
        XCTAssertTrue(container.preferredFocusEnvironments.first === player)
    }

    /// The coordinator's bar report reaches the container.
    func testCoordinatorReportsTheBar() {
        final class ImmediateCoordinator: NSObject, AVPlayerViewControllerAnimationCoordinator {
            func addCoordinatedAnimations(_ animations: (() -> Void)?, completion: ((Bool) -> Void)? = nil) {
                animations?()
                completion?(true)
            }
        }
        let container = PlayerContainerVC()
        container.skipVC = SkipButtonViewController()
        container.installSkipPillFocus()
        container.updateSkipPillFocus { $0.pillShows = true }
        let coordinator = TVPlayerView.Coordinator(onDismiss: {})
        coordinator.container = container
        coordinator.playerViewController(
            AVPlayerViewController(), willTransitionToVisibilityOfTransportBar: true, with: ImmediateCoordinator())
        XCTAssertTrue(container.skipPillFocus.takesMenu, "AVKit's own bar: the pill keeps the remote, Menu steps back")
        XCTAssertTrue(container.skipPillFocus.takesPlayPause, "and Play/Pause")
    }
}
