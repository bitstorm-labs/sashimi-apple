import SwiftUI
import UIKit
import XCTest
@testable import Sashimi

/// Home's Wrapped card is an ordinary focusable card: alone on screen, the
/// engine focuses it (Home makes it the default focus while it shows).
@MainActor
final class TVWrappedCardFocusTests: XCTestCase {
    func testTheCardTakesFocus() async throws {
        let focused = try await cardTakesFocus()
        XCTAssertTrue(focused, "The Wrapped card should take focus")
    }

    /// Hosts the card alone (the only thing that could take focus) and waits
    /// up to 2 s for the engine to focus something.
    private func cardTakesFocus() async throws -> Bool {
        let wrapped = try JSONDecoder().decode(Wrapped.self, from: Data(WrappedFixtures.fullJSON.utf8))
        let card = TVWrappedCard(wrapped: wrapped, onOpen: {}, onHide: {})
        let host = UIHostingController(rootView: card)
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "The test host has no window scene"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        for _ in 0..<40 {
            window.setNeedsFocusUpdate()
            window.updateFocusIfNeeded()
            if isInside(window, UIFocusSystem.focusSystem(for: window)?.focusedItem) { return true }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return false
    }

    /// Whether `item` sits in `window`'s focus-environment chain.
    private func isInside(_ window: UIWindow, _ item: UIFocusItem?) -> Bool {
        var environment: UIFocusEnvironment? = item
        while let current = environment {
            if let view = current as? UIView, view.isDescendant(of: window) { return true }
            environment = current.parentFocusEnvironment
        }
        return false
    }
}
