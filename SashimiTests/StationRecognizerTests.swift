import UIKit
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

    private func presses(_ type: UIPress.PressType) -> Set<UIPress> { [FakePress(type)] }

    private func stepRecognizer(shouldStep: Bool, allowed: [UIPress.PressType] = [.upArrow, .downArrow]) -> StationStepRecognizer {
        let recognizer = StationStepRecognizer { _ in }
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
        let recognizer = StationSelectRecognizer { _ in }
        recognizer.isActive = { true }

        recognizer.pressesBegan(presses(.select), with: UIPressesEvent())
        XCTAssertEqual(recognizer.state, .began)
        recognizer.pressesEnded(presses(.select), with: UIPressesEvent())

        XCTAssertEqual(recognizer.kind, .click)
        XCTAssertEqual(recognizer.state, .ended)
    }

    func testSelectHeldPastTheThresholdEndsAsAHoldWithoutARelease() async throws {
        let recognizer = StationSelectRecognizer { _ in }
        recognizer.isActive = { true }

        recognizer.pressesBegan(presses(.select), with: UIPressesEvent())
        try await Task.sleep(for: .milliseconds(900))

        XCTAssertEqual(recognizer.kind, .hold)
        XCTAssertEqual(recognizer.state, .ended)
    }

    func testReleasingBeforeTheThresholdNeverBecomesAHold() async throws {
        let recognizer = StationSelectRecognizer { _ in }
        recognizer.isActive = { true }

        recognizer.pressesBegan(presses(.select), with: UIPressesEvent())
        recognizer.pressesEnded(presses(.select), with: UIPressesEvent())
        try await Task.sleep(for: .milliseconds(900))

        XCTAssertEqual(recognizer.kind, .click)
    }

    func testSelectFailsWhenInactiveOrForAnotherButton() {
        let inactive = StationSelectRecognizer { _ in }
        inactive.isActive = { false }
        inactive.pressesBegan(presses(.select), with: UIPressesEvent())
        XCTAssertEqual(inactive.state, .failed)

        let wrongButton = StationSelectRecognizer { _ in }
        wrongButton.isActive = { true }
        wrongButton.pressesBegan(presses(.playPause), with: UIPressesEvent())
        XCTAssertEqual(wrongButton.state, .failed)
    }

    func testACancelledPressEndsNeitherAClickNorAHold() async throws {
        let recognizer = StationSelectRecognizer { _ in }
        recognizer.isActive = { true }

        recognizer.pressesBegan(presses(.select), with: UIPressesEvent())
        recognizer.pressesCancelled(presses(.select), with: UIPressesEvent())
        try await Task.sleep(for: .milliseconds(900))

        XCTAssertEqual(recognizer.state, .cancelled)
        XCTAssertEqual(recognizer.kind, .click)
    }
}
