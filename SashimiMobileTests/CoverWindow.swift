import UIKit
import XCTest

extension XCTestCase {
    /// Closes whatever is over `window`'s page when the test ends, and lets the
    /// window go only once that has gone. A cover on its way out still uses its
    /// window: with the window gone first, UIKit crashed in the middle of the
    /// dismissal (#1264).
    @MainActor @nonobjc
    func hideOnceUncovered(_ window: UIWindow, closing close: @escaping @MainActor () -> Void) {
        addTeardownBlock { @MainActor in
            close()
            let end = ContinuousClock.now + .seconds(30)
            while window.rootViewController?.presentedViewController != nil, ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertNil(window.rootViewController?.presentedViewController, "the cover never went away")
            window.isHidden = true
        }
    }
}
