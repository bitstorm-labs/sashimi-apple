import Combine
import SwiftUI
import XCTest
@testable import SashimiMobile

/// A film opened from Search restarted from the beginning after a while: the
/// app's root redrew, the title page under the player redrew with it, and
/// SwiftUI rebuilt the player. Two things keep that from happening.
@MainActor
final class PlayerSurvivesRedrawTests: XCTestCase {
    /// The system repeats the same network path; only a change may publish.
    func testAnUnchangedNetworkPathPublishesNothing() {
        let monitor = NetworkMonitor.shared
        let before = (monitor.isConnected, monitor.isExpensive, monitor.isConstrained)
        var published = 0
        let watch = monitor.objectWillChange.sink { published += 1 }
        defer { watch.cancel() }

        for _ in 0..<5 {
            monitor.pathDidChange(satisfied: before.0, expensive: before.1, constrained: before.2)
        }
        XCTAssertEqual(published, 0)

        monitor.pathDidChange(satisfied: !before.0, expensive: before.1, constrained: before.2)
        XCTAssertEqual(published, 1)
        monitor.pathDidChange(satisfied: before.0, expensive: before.1, constrained: before.2)
        XCTAssertEqual(monitor.isConnected, before.0)
    }

    /// `dismiss` changes with every redraw above a presented page. The title
    /// pages hold it (`DismissHolder`) instead of reading it.
    func testTitlePagesDoNotReadDismiss() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for path in ["Views/Phone/PhoneDetailView.swift", "Views/Detail/MobileDetailView.swift", "Views/Detail/MobileSeasonView.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent("SashimiMobile/\(path)"), encoding: .utf8)
            XCTAssertFalse(source.contains(#"@Environment(\.dismiss)"#), "\(path) redraws with the app's root: use DismissHolder")
        }
    }

    /// The held action still closes the page it was read on.
    func testHeldDismissClosesThePage() async throws {
        let holder = DismissHolder()
        let shown = Shown()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Presenter(shown: shown, holder: holder))
        window.makeKeyAndVisible()
        hideOnceUncovered(window) { shown.isPresented = false }

        shown.isPresented = true
        for _ in 0..<100 where window.rootViewController?.presentedViewController == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(window.rootViewController?.presentedViewController)
        try await Task.sleep(for: .milliseconds(600))

        holder()
        for _ in 0..<60 where shown.isPresented { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(shown.isPresented)
    }

    private final class Shown: ObservableObject { @Published var isPresented = false }

    private struct Presenter: View {
        @ObservedObject var shown: Shown
        let holder: DismissHolder
        var body: some View {
            Text("under").fullScreenCover(isPresented: $shown.isPresented) { Text("page").holdsDismiss(in: holder) }
        }
    }
}
