import SwiftUI
import UIKit
import XCTest
@testable import Sashimi

/// #943: motion that respects Reduce Motion and VoiceOver, and accent text that
/// is readable on the app background.
final class AccessibilityPassTests: XCTestCase {
    func testHeroRotatesOnlyWithoutReduceMotionOrVoiceOver() {
        XCTAssertTrue(HeroSection.autoAdvances(slideCount: 3, isPaused: false, reduceMotion: false, voiceOver: false))
        XCTAssertFalse(HeroSection.autoAdvances(slideCount: 3, isPaused: false, reduceMotion: true, voiceOver: false))
        XCTAssertFalse(HeroSection.autoAdvances(slideCount: 3, isPaused: false, reduceMotion: false, voiceOver: true),
                       "the hero is one VoiceOver element; its label must not change under the cursor")
        XCTAssertFalse(HeroSection.autoAdvances(slideCount: 3, isPaused: true, reduceMotion: false, voiceOver: false))
        XCTAssertFalse(HeroSection.autoAdvances(slideCount: 1, isPaused: false, reduceMotion: false, voiceOver: false))
    }

    func testAccentTextMeetsWCAGAAOnTheBackground() {
        let background = Color(red: 0.07, green: 0.07, blue: 0.09)      // both apps' background
        for kind in [ServerKind.jellyfin, .plex] {
            let ratio = Self.contrast(ServerAccent.lifted(for: kind), background)
            XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(kind) accent text is \(ratio):1")
        }
        // Why the text colour exists: the brand purple alone fails AA.
        XCTAssertLessThan(Self.contrast(ServerAccent.jellyfin, background), 4.5)
    }

    private static func luminance(_ color: Color) -> Double {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func linear(_ channel: CGFloat) -> Double {
            let value = Double(channel)
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    private static func contrast(_ first: Color, _ second: Color) -> Double {
        let (lighter, darker) = (max(luminance(first), luminance(second)), min(luminance(first), luminance(second)))
        return (lighter + 0.05) / (darker + 0.05)
    }
}
