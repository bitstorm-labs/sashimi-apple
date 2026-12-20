import UIKit
import UIKit.UIGestureRecognizerSubclass
import XCTest
@testable import Sashimi

/// The remote's channel controls on a station. Both recognizers were found
/// working only by trial on a real Apple TV, and a regression leaves a dead
/// remote on every channel: these pin their press handling as UIKit hands
/// it over. How AVKit's own recognizers compete with them is device-only.
@MainActor
final class StationRecognizerTests: XCTestCase {
    private final class FakePress: UIPress {
        private let pressType: UIPress.PressType
        init(_ type: UIPress.PressType) {
            pressType = type
            super.init()
        }
        override var type: UIPress.PressType { pressType }
    }

    /// The hold timer is a main-queue block; a block queued with the same
    /// delay afterwards runs after it, so this returns once the hold window
    /// has certainly been handled, without a guessed sleep.
    private func afterTheHoldWindow(of recognizer: StationSelectRecognizer) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.asyncAfter(deadline: .now() + recognizer.holdDelay) { continuation.resume() }
        }
    }

    private func selectRecognizer() -> StationSelectRecognizer {
        let recognizer = RecordingSelect { _ in }
        recognizer.isActive = { true }
        recognizer.holdDelay = 0.05
        return recognizer
    }

    /// UIKit drops `state` writes on a recognizer that is not attached to a
    /// view, so these keep the state they were given.
    private final class RecordingStep: StationStepRecognizer {
        private var recorded = UIGestureRecognizer.State.possible
        override var state: UIGestureRecognizer.State {
            get { recorded }
            set { recorded = newValue }
        }
    }

    private final class RecordingSelect: StationSelectRecognizer {
        private var recorded = UIGestureRecognizer.State.possible
        override var state: UIGestureRecognizer.State {
            get { recorded }
            set { recorded = newValue }
        }
    }

    private func presses(_ type: UIPress.PressType) -> Set<UIPress> { [FakePress(type)] }

    private func stepRecognizer(shouldStep: Bool, allowed: [UIPress.PressType] = [.upArrow, .downArrow]) -> StationStepRecognizer {
        let recognizer = RecordingStep { _ in }
        recognizer.shouldStep = { shouldStep }
        recognizer.allowedPressTypes = allowed.map { NSNumber(value: $0.rawValue) }
        return recognizer
    }

    func testStepRecognizesTheMomentAnAllowedPressBegins() {
        let recognizer = stepRecognizer(shouldStep: true)

        recognizer.pressesBegan(presses(.downArrow), with: UIPressesEvent())

        XCTAssertEqual(recognizer.state, .recognized)
    }

    /// Off a station (or with the transport bar up) AVKit keeps up and down.
    func testStepFailsWhenTheStationDoesNotWantSteps() {
        let recognizer = stepRecognizer(shouldStep: false)

        recognizer.pressesBegan(presses(.downArrow), with: UIPressesEvent())

        XCTAssertEqual(recognizer.state, .failed)
    }

    func testStepFailsForAPressTypeItWasNotGiven() {
        let recognizer = stepRecognizer(shouldStep: true, allowed: [.upArrow])

        recognizer.pressesBegan(presses(.downArrow), with: UIPressesEvent())

        XCTAssertEqual(recognizer.state, .failed)
    }

    func testSelectClickEndsAsAClick() {
        let recognizer = RecordingSelect { _ in }
        recognizer.isActive = { true }

        recognizer.pressesBegan(presses(.select), with: UIPressesEvent())
        XCTAssertEqual(recognizer.state, .began)
        recognizer.pressesEnded(presses(.select), with: UIPressesEvent())

        XCTAssertEqual(recognizer.kind, .click)
        XCTAssertEqual(recognizer.state, .ended)
    }

    func testSelectHeldPastTheThresholdEndsAsAHoldWithoutARelease() async {
        let recognizer = selectRecognizer()

        recognizer.pressesBegan(presses(.select), with: UIPressesEvent())
        await afterTheHoldWindow(of: recognizer)

        XCTAssertEqual(recognizer.kind, .hold)
        XCTAssertEqual(recognizer.state, .ended)
    }

    func testReleasingBeforeTheThresholdNeverBecomesAHold() async {
        let recognizer = selectRecognizer()

        recognizer.pressesBegan(presses(.select), with: UIPressesEvent())
        recognizer.pressesEnded(presses(.select), with: UIPressesEvent())
        await afterTheHoldWindow(of: recognizer)

        XCTAssertEqual(recognizer.kind, .click)
    }

    func testSelectFailsWhenInactiveOrForAnotherButton() {
        let inactive = RecordingSelect { _ in }
        inactive.isActive = { false }
        inactive.pressesBegan(presses(.select), with: UIPressesEvent())
        XCTAssertEqual(inactive.state, .failed)

        let wrongButton = RecordingSelect { _ in }
        wrongButton.isActive = { true }
        wrongButton.pressesBegan(presses(.playPause), with: UIPressesEvent())
        XCTAssertEqual(wrongButton.state, .failed)
    }

    func testACancelledPressEndsNeitherAClickNorAHold() async {
        let recognizer = selectRecognizer()

        recognizer.pressesBegan(presses(.select), with: UIPressesEvent())
        recognizer.pressesCancelled(presses(.select), with: UIPressesEvent())
        await afterTheHoldWindow(of: recognizer)

        XCTAssertEqual(recognizer.state, .cancelled)
        XCTAssertEqual(recognizer.kind, .click)
    }
}
