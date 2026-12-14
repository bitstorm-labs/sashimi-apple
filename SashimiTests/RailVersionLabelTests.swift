import UIKit
import XCTest
@testable import Sashimi

/// The collapsed tvOS rail leaves 56pt for the version; it used to ellipsise
/// ("v1.6…"). The label may scale down to RailVersionLabel.minimumScale, so
/// the text at that scale has to fit.
final class RailVersionLabelTests: XCTestCase {
    private func width(_ text: String, scale: CGFloat) -> CGFloat {
        let font = UIFont.systemFont(ofSize: RailVersionLabel.fontSize * scale, weight: .medium)
        return (text as NSString).size(withAttributes: [.font: font]).width
    }

    func testCurrentVersionFitsCollapsedRailAtMinimumScale() {
        XCTAssertLessThanOrEqual(
            width("v1.6.105", scale: RailVersionLabel.minimumScale),
            RailVersionLabel.collapsedContentWidth
        )
    }

    func testLongVersionStillFits() {
        XCTAssertLessThanOrEqual(
            width("v1.12.105", scale: RailVersionLabel.minimumScale),
            RailVersionLabel.collapsedContentWidth
        )
    }
}
