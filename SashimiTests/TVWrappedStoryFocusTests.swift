import SwiftUI
import UIKit
import XCTest
@testable import Sashimi

/// The Apple TV story is driven by the remote alone, so it must hold focus the
/// moment it appears: with nothing focused, a press goes nowhere.
@MainActor
final class TVWrappedStoryFocusTests: XCTestCase {
    func testTheStoryTakesFocusWhenPresented() async throws {
        let wrapped = try JSONDecoder().decode(Wrapped.self, from: Data(WrappedFixtures.fullJSON.utf8))
        let host = UIHostingController(rootView: TVWrappedStoryView(wrapped: wrapped, posters: [:], onClose: {}))
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "The test host has no window scene"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        // Up to 2 s, the same way FocusRingColorTests waits for the engine.
        var focused = false
        for _ in 0..<40 {
            window.setNeedsFocusUpdate()
            window.updateFocusIfNeeded()
            if isInside(window, UIFocusSystem.focusSystem(for: window)?.focusedItem) {
                focused = true
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(focused, "Nothing in the story took focus, so remote presses would be lost")
    }

    func testTheClockRunsOnlyWhenActiveWithoutVoiceOverOrAPause() {
        XCTAssertFalse(TVWrappedStoryControls.isPaused(isActive: true, voiceOver: false, remotePaused: false))
        XCTAssertTrue(TVWrappedStoryControls.isPaused(isActive: false, voiceOver: false, remotePaused: false))
        XCTAssertTrue(TVWrappedStoryControls.isPaused(isActive: true, voiceOver: true, remotePaused: false))
        XCTAssertTrue(TVWrappedStoryControls.isPaused(isActive: true, voiceOver: false, remotePaused: true))
    }

    /// Whether `item` sits in `window`'s focus-environment chain. SwiftUI's
    /// focused items are responder proxies, not views, so walk the parents.
    private func isInside(_ window: UIWindow, _ item: UIFocusItem?) -> Bool {
        var environment: UIFocusEnvironment? = item
        while let current = environment {
            if let view = current as? UIView, view.isDescendant(of: window) { return true }
            environment = current.parentFocusEnvironment
        }
        return false
    }
}
