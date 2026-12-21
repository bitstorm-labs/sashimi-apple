import XCTest
@testable import Sashimi

/// The Requests list's action dialog hands a destructive choice on to its
/// confirmation when the dialog closes, not after a fixed delay (#1061).
final class DialogHandoffTests: XCTestCase {
    func testTheFollowUpWaitsForTheDialogToClose() {
        var handoff = DialogHandoff<String, Int>()
        handoff.chosen = "request"

        handoff.queue(1)

        XCTAssertNil(handoff.followUp, "the confirmation would overlap the dialog still on screen")

        handoff.dialogClosed()

        XCTAssertNil(handoff.chosen)
        XCTAssertEqual(handoff.followUp, 1, "the confirmation should open as soon as the dialog has closed")
    }

    func testAChoiceMadeAfterTheBindingClearedStillFollowsUp() {
        var handoff = DialogHandoff<String, Int>()
        handoff.chosen = "request"
        handoff.dialogClosed()

        handoff.queue(2)

        XCTAssertEqual(handoff.followUp, 2)
    }

    func testClosingWithoutAChoiceOpensNothing() {
        var handoff = DialogHandoff<String, Int>()
        handoff.chosen = "request"

        handoff.dialogClosed()

        XCTAssertNil(handoff.followUp)
    }

    func testAFollowUpIsShownOnce() {
        var handoff = DialogHandoff<String, Int>()
        handoff.chosen = "request"
        handoff.queue(3)
        handoff.dialogClosed()
        handoff.followUp = nil

        handoff.chosen = "another"
        handoff.dialogClosed()

        XCTAssertNil(handoff.followUp, "an answered confirmation came back")
    }
}
