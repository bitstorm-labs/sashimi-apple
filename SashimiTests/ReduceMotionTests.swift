import SwiftUI
import XCTest
#if os(tvOS)
@testable import Sashimi
#else
@testable import SashimiMobile
#endif

/// #943: what both apps draw differently for Reduce Motion, VoiceOver and
/// low contrast.
@MainActor
final class ReduceMotionTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private func show(_ page: some View) async throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        self.window = window
        try await ScreenReader.present(page, in: window)
        return window
    }

    private final class Model: ObservableObject {
        @Published var isFocused = false
        var changes: [Bool] = []
    }

    private struct Card: View {
        @ObservedObject var model: Model
        var body: some View {
            Color.gray
                .scaleEffect(model.isFocused ? 1.1 : 1)
                .transaction(value: model.isFocused) { model.changes.append($0.animation != nil) }
                .motion(.spring(), value: model.isFocused)
        }
    }

    func testReduceMotionChangesAtOnce() async throws {
        for isReduced in [false, true] {
            let model = Model()
            _ = try await show(Card(model: model).environment(\._accessibilityReduceMotion, isReduced))
            model.changes = []
            model.isFocused = true
            for _ in 0..<600 where model.changes.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(model.changes.contains(true), !isReduced, "Reduce Motion \(isReduced): \(model.changes)")
        }
    }

    func testALoadingWheelHasAName() async throws {
        XCTAssertTrue(ScreenReader.isOn)
        let page = try await show(LoadingWheel())
        for _ in 0..<600 where ScreenReader.elements(in: page).isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(ScreenReader.elements(in: page).compactMap(\.accessibilityLabel), ["Loading..."])
    }

    /// WCAG's least for a bar against what is behind it.
    func testTheWatchedBarStandsOutFromItsTrack() {
        for kind in [ServerKind.jellyfin, .plex] {
            let (bar, track) = (Self.luminance(ServerAccent.color(for: kind)), Self.luminance(ServerAccent.progressTrack(for: kind)))
            XCTAssertGreaterThanOrEqual((bar + 0.05) / (track + 0.05), 3, "\(kind)")
        }
    }

    private static func luminance(_ color: Color) -> Double {
        var (red, green, blue, alpha) = (CGFloat.zero, CGFloat.zero, CGFloat.zero, CGFloat.zero)
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func linear(_ part: CGFloat) -> Double {
            let part = Double(part)
            return part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}
