import UIKit
import XCTest
@testable import Sashimi

/// The collapsed tvOS rail's content column is 56pt. The version first
/// ellipsised there ("v1.6…"), then (#936) shrank to ~9pt to fit. It must now
/// draw at full size: the label gets the rail width less a small inset.
final class RailVersionLabelTests: XCTestCase {
    private func width(_ text: String, scale: CGFloat) -> CGFloat {
        let font = UIFont.systemFont(ofSize: RailVersionLabel.fontSize * scale, weight: .medium)
        return (text as NSString).size(withAttributes: [.font: font]).width
    }

    func testCurrentVersionFitsCollapsedRailAtFullSize() {
        XCTAssertLessThanOrEqual(width("v1.6.105", scale: 1), RailVersionLabel.collapsedLabelWidth)
    }

    func testLongVersionFitsAtFullSize() {
        XCTAssertLessThanOrEqual(width("v1.12.105", scale: 1), RailVersionLabel.collapsedLabelWidth)
    }

    func testLabelStaysInsideTheRail() {
        // 120pt rail: the outset may use the padding but not cross the edge.
        XCTAssertLessThan(RailVersionLabel.collapsedOutset, 32)
    }

    func testLabelIsNotShrunkToUnreadable() {
        // 15pt scaled by the floor must stay above 13pt on a TV.
        XCTAssertGreaterThanOrEqual(RailVersionLabel.fontSize * RailVersionLabel.minimumScale, 13)
    }
}
