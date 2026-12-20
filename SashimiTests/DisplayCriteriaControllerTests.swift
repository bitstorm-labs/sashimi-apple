import AVKit
import UIKit
import XCTest
@testable import Sashimi

/// The real `DisplayCriteriaController` (the view model's tests use a
/// recorder). Whether the TV actually switches mode, and only when Match
/// Content is on, is hardware-only; these cover what the class decides
/// itself: it asks the window every time, leaves no criteria behind, and is
/// safe to clear repeatedly or without a window.
///
/// Known limit: the tvOS simulator does not honour `preferredDisplayCriteria`,
/// so the "nothing left behind" assertions below pass even if `apply` did
/// nothing. Only the window-lookup count and the no-crash cases can fail on
/// the simulator; the criteria themselves need a real Apple TV.
@MainActor
final class DisplayCriteriaControllerTests: XCTestCase {
    private let plan = DisplayCriteriaPlan(transfer: .pq, refreshRate: 23.976, width: 3840, height: 2160)

    private func makeWindow() throws -> UIWindow {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "The test host has no window scene"
        )
        return UIWindow(windowScene: scene)
    }

    func testApplyThenClearLeavesNoPreferredCriteria() throws {
        let window = try makeWindow()
        let controller = DisplayCriteriaController { window }

        controller.apply(plan)
        controller.clear()

        XCTAssertNil(window.avDisplayManager.preferredDisplayCriteria)
    }

    func testAPlanlessApplyAfterAPlanClearsIt() throws {
        let window = try makeWindow()
        let controller = DisplayCriteriaController { window }

        controller.apply(plan)
        controller.apply(nil)

        XCTAssertNil(window.avDisplayManager.preferredDisplayCriteria)
    }

    func testClearIsIdempotentAndSafeBeforeAnyApply() throws {
        let window = try makeWindow()
        let controller = DisplayCriteriaController { window }

        controller.clear()
        controller.clear()

        XCTAssertNil(window.avDisplayManager.preferredDisplayCriteria)
    }

    /// The window is read per call: a host whose view had no window at the
    /// first apply gets one at the next.
    func testTheWindowIsAskedForOnEveryApply() throws {
        let window = try makeWindow()
        var asked = 0
        let controller = DisplayCriteriaController { asked += 1; return window }

        controller.apply(plan)
        controller.apply(plan)
        controller.apply(nil)

        XCTAssertEqual(asked, 3)
    }

    func testNoWindowIsANoOp() {
        let controller = DisplayCriteriaController { nil }

        controller.apply(plan)
        controller.apply(nil)
        controller.clear()
    }
}
