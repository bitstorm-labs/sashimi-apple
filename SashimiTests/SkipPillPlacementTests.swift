import AVKit
import XCTest
@testable import Sashimi

/// The Skip Intro/Credits pill on Apple's player: clear of the transport bar
/// while it shows, back in its usual spot when it hides (#945).
@MainActor
final class SkipPillPlacementTests: XCTestCase {
    private final class ImmediateCoordinator: NSObject, AVPlayerViewControllerAnimationCoordinator {
        func addCoordinatedAnimations(_ animations: (() -> Void)?, completion: ((Bool) -> Void)? = nil) {
            animations?()
            completion?(true)
        }
    }

    func testPillRisesAboveTheTransportBarAndReturns() {
        let skip = SkipButtonViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.rootViewController = skip
        window.isHidden = false
        defer { window.isHidden = true }
        skip.update(segment: MediaSegmentDto(id: "intro", type: .intro, startSeconds: 10, endSeconds: 70)) { 20 }
        skip.view.layoutIfNeeded()
        func pill() -> CGRect { skip.button.convert(skip.button.bounds, to: skip.view) }
        let usual = pill()

        let coordinator = TVPlayerView.Coordinator(onDismiss: {})
        coordinator.skipVC = skip
        let player = AVPlayerViewController()
        func transportBar(visible: Bool) {
            coordinator.playerViewController(
                player, willTransitionToVisibilityOfTransportBar: visible, with: ImmediateCoordinator())
        }

        transportBar(visible: true)
        let controlsTop = skip.view.bounds.maxY - TVPlayerView.Coordinator.transportBarHeight
        XCTAssertEqual(pill().maxY, controlsTop - 24, accuracy: 0.5)
        XCTAssertEqual(pill().maxX, usual.maxX, accuracy: 0.5, "Only moves up")
        // A second report of the same state must not stack the lift.
        transportBar(visible: true)
        XCTAssertEqual(pill().maxY, controlsTop - 24, accuracy: 0.5)

        transportBar(visible: false)
        XCTAssertEqual(pill().maxY, usual.maxY, accuracy: 0.5, "Back in its usual spot")
    }
}
