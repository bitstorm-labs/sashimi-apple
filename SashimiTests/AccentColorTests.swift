import SwiftUI
import UIKit
import XCTest
@testable import Sashimi

/// Task 18a: the accent follows the active server. Jellyfin keeps today's
/// purple and white; Plex is Plex gold with a dark foreground.
@MainActor
final class AccentColorTests: XCTestCase {
    override func tearDown() async throws {
        ServerAccent.testSession = nil
        try await super.tearDown()
    }

    func testJellyfinAccentIsUnchanged() {
        assertRGB(ServerAccent.color(for: .jellyfin), 140, 92, 199)
        assertRGB(ServerAccent.foreground(for: .jellyfin), 255, 255, 255)
        // The 4K badge / selected rail item keep the logo purple (#BD3EED).
        assertRGB(ServerAccent.logoColor(for: .jellyfin), 189, 62, 237)
    }

    func testPlexAccentIsPlexGold() {
        assertRGB(ServerAccent.color(for: .plex), 0xE5, 0xA0, 0x0D)
        assertRGB(ServerAccent.logoColor(for: .plex), 0xE5, 0xA0, 0x0D)
    }

    func testForegroundOnPlexAccentIsDark() {
        let foreground = rgb(ServerAccent.foreground(for: .plex))
        XCTAssertLessThan(luminance(foreground), 0.05, "text on gold is near-black")
        // WCAG contrast of the foreground on the gold: at least AA for text (4.5).
        let gold = luminance(rgb(ServerAccent.color(for: .plex)))
        XCTAssertGreaterThan((gold + 0.05) / (luminance(foreground) + 0.05), 4.5)
        // And on the dimmed gold of a counting-down Play button.
        let deep = luminance(rgb(ServerAccent.deep(for: .plex)))
        XCTAssertGreaterThan((deep + 0.05) / (luminance(foreground) + 0.05), 4.5)
    }

    func testThemeIsPurpleWithNoActiveServer() {
        ServerAccent.testSession = SessionManager(restoreOnLaunch: false, initialServers: [],
                                                  initialActiveServerId: nil, initialDefaultServerId: nil)
        assertRGB(SashimiTheme.accent, 140, 92, 199)
        assertRGB(SashimiTheme.accentForeground, 255, 255, 255)
    }

    /// Jellyfin's focused pill (white foreground) and every unfocused pill
    /// keep the single white label they always drew; only Plex's focused
    /// pill is split.
    func testSkipPillSplitsLabelOnlyForADarkForegroundWhileFocused() {
        let jellyfin = ServerAccent.foreground(for: .jellyfin)
        let plex = ServerAccent.foreground(for: .plex)
        XCTAssertFalse(SkipSegmentPill.splitsLabel(foreground: jellyfin, isHighlighted: true))
        XCTAssertFalse(SkipSegmentPill.splitsLabel(foreground: jellyfin, isHighlighted: false))
        XCTAssertFalse(SkipSegmentPill.splitsLabel(foreground: plex, isHighlighted: false))
        XCTAssertTrue(SkipSegmentPill.splitsLabel(foreground: plex, isHighlighted: true))
    }

    // MARK: - Helpers

    private func luminance(_ rgb: RGB) -> Double {
        func channel(_ value: Double) -> Double {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(rgb.red) + 0.7152 * channel(rgb.green) + 0.0722 * channel(rgb.blue)
    }
}

/// A colour's sRGB components, 0...1.
struct RGB {
    let red: Double
    let green: Double
    let blue: Double
}

func rgb(_ color: Color) -> RGB {
    var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
    UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    return RGB(red: Double(red), green: Double(green), blue: Double(blue))
}

/// Asserts a colour's 8-bit sRGB components.
func assertRGB(_ color: Color, _ red: Int, _ green: Int, _ blue: Int,
               file: StaticString = #filePath, line: UInt = #line) {
    let value = rgb(color)
    XCTAssertEqual(Int((value.red * 255).rounded()), red, "red", file: file, line: line)
    XCTAssertEqual(Int((value.green * 255).rounded()), green, "green", file: file, line: line)
    XCTAssertEqual(Int((value.blue * 255).rounded()), blue, "blue", file: file, line: line)
}

/// The switch itself, through a real SessionManager going Jellyfin → Plex →
/// Jellyfin (SessionManagerPlexTests' stubs and helpers).
extension SessionManagerPlexTests {
    func testAccentFollowsActiveServerKind() async throws {
        let (manager, jellyfin) = await jellyfinSession()
        ServerAccent.testSession = manager
        defer { ServerAccent.testSession = nil }
        assertRGB(SashimiTheme.accent, 140, 92, 199)
        assertRGB(SashimiTheme.focus, 140, 92, 199)

        let jellyfinIdentity = manager.activeSessionIdentity
        _ = try await addPlex(manager)
        XCTAssertEqual(manager.activeServer?.kind, .plex)
        // The root view is keyed on this, so the switch redraws every accent.
        XCTAssertNotEqual(manager.activeSessionIdentity, jellyfinIdentity)
        assertRGB(SashimiTheme.accent, 0xE5, 0xA0, 0x0D)
        assertRGB(SashimiTheme.focus, 0xE5, 0xA0, 0x0D)
        XCTAssertLessThan(rgb(SashimiTheme.accentForeground).red, 0.2)

        let plexIdentity = manager.activeSessionIdentity
        await manager.switchServer(to: jellyfin.id)
        XCTAssertNotEqual(manager.activeSessionIdentity, plexIdentity)
        assertRGB(SashimiTheme.accent, 140, 92, 199)
        assertRGB(SashimiTheme.accentForeground, 255, 255, 255)
    }
}
