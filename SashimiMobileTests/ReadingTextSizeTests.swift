import SwiftUI
import XCTest
@testable import SashimiMobile

/// #943: title pages and Settings follow every text size; the other screens
/// stop at the first accessibility size.
@MainActor
final class ReadingTextSizeTests: XCTestCase {
    private var window: UIWindow?

    override func setUp() async throws {
        XCTAssertTrue(ScreenReader.isOn, "no way to read the page")
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private func show(_ page: some View, _ size: DynamicTypeSize) async throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window?.isHidden = true
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 2400)
        self.window = window
        try await ScreenReader.present(page.environment(\.dynamicTypeSize, size), in: window)
        return window
    }

    private final class Seen { var sizes: [String: DynamicTypeSize] = [:] }

    private struct Probe: View {
        let name: String
        let seen: Seen
        @Environment(\.dynamicTypeSize) private var size
        var body: some View {
            Text(name).onAppear { seen.sizes[name] = size }
        }
    }

    func testOnlyReadingPagesGoPastTheFirstAccessibilitySize() async throws {
        let player = PlayerViewModel(client: FakeMediaServerClient(kind: .jellyfin))
        for size in [DynamicTypeSize.large, .accessibility5] {
            let seen = Seen()
            let app = VStack {
                Probe(name: "screen", seen: seen)
                VStack {
                    Probe(name: "reading", seen: seen)
                    Probe(name: "card", seen: seen).cardTextSize()
                    Probe(name: "player", seen: seen).modifier(PlayerVoiceOver(viewModel: player, onClose: {}, revealControls: {}))
                }
                .readingTextSize()
            }
            _ = try await show(app.appTextSize(), size)
            for _ in 0..<600 where seen.sizes.count < 4 { try await Task.sleep(for: .milliseconds(50)) }
            let capped = min(size, .accessibility1)
            XCTAssertEqual(seen.sizes, ["screen": capped, "reading": size, "card": capped, "player": capped])
        }
    }

    /// A row in "Customize Home": its name beside its switch, and over it once
    /// the text is large.
    func testARowStacksOnlyAtTheAccessibilitySizes() async throws {
        let row = try XCTUnwrap(HomeRowSettings.shared.rows.first)
        for size in [DynamicTypeSize.large, .accessibility5] {
            let page = try await show(NavigationStack { HomeRowOrderView() }, size)
            func frames() -> (switch: CGRect, name: CGRect)? {
                let all = ScreenReader.elements(in: page)
                guard let control = all.first(where: { $0.accessibilityLabel == "Show \(row.displayName) on Home" }),
                      let name = all.first(where: { $0.accessibilityLabel?.hasPrefix(row.displayName) == true }) else { return nil }
                return (control.accessibilityFrame, name.accessibilityFrame)
            }
            for _ in 0..<600 where frames() == nil { try await Task.sleep(for: .milliseconds(50)) }
            let row = try XCTUnwrap(frames())
            if size.isAccessibilitySize {
                XCTAssertLessThan(row.name.midY, row.switch.minY, "\(size): \(row)")
            } else {
                XCTAssertLessThan(abs(row.name.midY - row.switch.midY), 12, "\(size): \(row)")
                XCTAssertGreaterThan(row.name.minX, row.switch.midX, "\(size): \(row)")
            }
            XCTAssertLessThanOrEqual(row.name.maxX, 402, "\(size)")
        }
    }

    /// The words had half the width beside the icon: "Re-quests".
    func testAnIconGoesAboveItsTextOnlyAtTheAccessibilitySizes() {
        func size(_ text: DynamicTypeSize, _ label: some View) -> CGSize {
            UIHostingController(rootView: label.dynamicTypeSize(text)).sizeThatFits(in: CGSize(width: 400, height: 1000))
        }
        let label = Label("Requests", systemImage: "tray.and.arrow.down")
        XCTAssertEqual(size(.large, label.labelStyle(ReadingLabelStyle())), size(.large, label))
        XCTAssertLessThan(size(.accessibility5, label.labelStyle(ReadingLabelStyle())).width, size(.accessibility5, label).width - 20)
    }

    func testAnOpenedOverviewIsShownWhole() {
        XCTAssertEqual(DetailText.overviewLines(isExpanded: false, usual: 2, textSize: .accessibility5), 2)
        XCTAssertEqual(DetailText.overviewLines(isExpanded: true, usual: 2, textSize: .large), 50)
        XCTAssertNil(DetailText.overviewLines(isExpanded: true, usual: 2, textSize: .accessibility3))
    }
}
