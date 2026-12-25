import SwiftUI
import XCTest
@testable import Sashimi

/// The hero's timer across a refresh that adds or drops slides (#1070),
/// in the real view: its timer holds the slides it was scheduled with.
@MainActor
final class HeroSlideCountTests: XCTestCase {
    private final class Model: ObservableObject {
        @Published var slides: [HeroSlide] = []
        @Published var index = 0
        var isOnScreen = false
    }

    private struct Host: View {
        @ObservedObject var model: Model
        var body: some View {
            HeroSection(slides: model.slides, libraryNames: [:], currentIndex: $model.index, layout: .tv)
                .environment(\.scenePhase, .active)
                .onAppear { model.isOnScreen = true }
        }
    }

    private var window: UIWindow?

    override func tearDown() async throws {
        window?.rootViewController = nil
        window?.isHidden = true
        window = nil
        HeroSection.slideDuration = 6
        try await super.tearDown()
    }

    private func slides(_ count: Int) throws -> [HeroSlide] {
        try (1...count).map {
            .library(try JSONDecoder().decode(BaseItemDto.self, from: Data("{\"Id\":\"m\($0)\",\"Name\":\"m\($0)\",\"Type\":\"Movie\"}".utf8)))
        }
    }

    private func show(_ model: Model) throws {
        try XCTSkipIf(UIAccessibility.isReduceMotionEnabled || UIAccessibility.isVoiceOverRunning, "the hero does not rotate")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.rootViewController = UIHostingController(rootView: Host(model: model))
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        self.window = window
    }

    /// Ends with the move; the limit (30 s) only ends a hang.
    private func waitForMove(of model: Model, from index: Int) async throws {
        for _ in 0..<1500 where model.index == index { try await Task.sleep(for: .milliseconds(20)) }
    }

    /// Home first showed one slide, which has no timer; a refresh added more.
    func testSlidesAddedToASingleSlideHeroStartItRotating() async throws {
        HeroSection.slideDuration = 0.2
        let model = Model()
        model.slides = try slides(1)
        try show(model)
        // On screen before the refresh, so appearing is not what starts it.
        for _ in 0..<500 where !model.isOnScreen { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.isOnScreen)

        model.slides = try slides(3)
        try await waitForMove(of: model, from: 0)

        XCTAssertNotEqual(model.index, 0, "the hero never rotated")
    }

    /// The last of the slides left is on screen when the others go: the
    /// next one is the first, not a slide that no longer exists.
    func testAfterSlidesAreDroppedTheHeroWrapsAtTheNewCount() async throws {
        // Long enough that a slow first render cannot let the timer from
        // before the drop fire first.
        HeroSection.slideDuration = 5
        let model = Model()
        model.slides = try slides(3)
        model.index = 1
        try show(model)

        model.slides = try slides(2)
        try await waitForMove(of: model, from: 1)

        XCTAssertEqual(model.index, 0)
    }
}
