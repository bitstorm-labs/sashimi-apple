import XCTest
@testable import Sashimi

/// The Resume Threshold setting never asks (#994): the player resumes on its
/// own past the threshold and starts over below it, and 0 resumes from any
/// saved position. The labels say so; the stored values are unchanged.
final class ResumeThresholdLabelTests: XCTestCase {
    func testZeroIsAlwaysResumeAsOnIPhone() {
        XCTAssertEqual(ResumeThresholdSettingsView.label(for: 0), String(localized: "Always resume"))
    }

    func testTheCaptionDoesNotPromiseAPrompt() {
        XCTAssertFalse(ResumeThresholdSettingsView.caption.localizedCaseInsensitiveContains("ask"),
                       "nothing asks: \(ResumeThresholdSettingsView.caption)")
    }

    func testTheStoredValuesAreUnchanged() {
        XCTAssertEqual(ResumeThresholdSettingsView.thresholdOptions.map(\.value), SettingsSync.resumeThresholds)
    }

    func testOtherValuesKeepTheirNames() {
        XCTAssertEqual(ResumeThresholdSettingsView.label(for: 30), String(localized: "30 seconds"))
        XCTAssertEqual(ResumeThresholdSettingsView.label(for: 600), String(localized: "10 minutes"))
    }
}
