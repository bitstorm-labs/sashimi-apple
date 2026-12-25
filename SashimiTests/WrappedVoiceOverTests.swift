import SwiftUI
import XCTest
@testable import Sashimi

/// #943: Wrapped on Apple TV, read the way VoiceOver does.
@MainActor
final class WrappedVoiceOverTests: XCTestCase {
    override func tearDown() async throws { Announcement.testObserver = nil }

    func testEachCardIsSaidWhole() throws {
        let wrapped = try JSONDecoder().decode(Wrapped.self, from: Data(WrappedFixtures.fullJSON.utf8))
        XCTAssertEqual(WrappedCardText.spoken(.showOfYear, wrapped: wrapped, position: 4, of: 8).components(separatedBy: ". ").prefix(2),
                       ["Show of the year", "Doctor Who"])
        XCTAssertTrue(WrappedCardText.spoken(.summary, wrapped: wrapped, position: 8, of: 8).contains("Episodes: 2,237"))
        for card in WrappedPolicy.cards(for: wrapped) {
            let spoken = WrappedCardText.spoken(card, wrapped: wrapped, position: 1, of: 8)
            XCTAssertGreaterThan(spoken.components(separatedBy: ". ").count, 2, "\(card): \(spoken)")
        }
    }

    func testMovingOnSaysTheNextCard() async throws {
        XCTAssertTrue(ScreenReader.isOn, "no way to read the page")
        var said: [String] = []
        Announcement.testObserver = { said.append($0) }
        let wrapped = try JSONDecoder().decode(Wrapped.self, from: Data(WrappedFixtures.fullJSON.utf8))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: TVWrappedStoryView(wrapped: wrapped, posters: [:], onClose: {}))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        func card() -> NSObject? { ScreenReader.elements(in: window).first { $0.accessibilityLabel?.contains("Item ") == true } }
        // The limits only end a hang.
        for _ in 0..<600 where card() == nil { try await Task.sleep(for: .milliseconds(50)) }
        try XCTUnwrap(card()).accessibilityIncrement()
        for _ in 0..<600 where said.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(said.first?.contains("Item 2 of") == true, "\(said)")
    }
}
