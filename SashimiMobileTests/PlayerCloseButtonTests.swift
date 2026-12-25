import SwiftUI
import XCTest
@testable import SashimiMobile

/// The player closes from the top right corner on an iPad, and from the top
/// left on an iPhone and the Mac (#1200). The screens are the real ones, read
/// the way VoiceOver reads them.
@MainActor
final class PlayerCloseButtonTests: XCTestCase {
    private var window: UIWindow?

    /// SwiftUI describes its views only to a running assistive technology or
    /// UI test. This is the switch a UI test turns on.
    private static let describesViews: Bool = {
        guard let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let symbol = dlsym(library, "_AXSSetAutomationEnabled") else { return false }
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(1)
        return true
    }()

    override func setUp() async throws {
        XCTAssertTrue(Self.describesViews, "no way to read the player's buttons")
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    func testTheControlsCloseOnTheRightOnIPadAndOnTheLeftOnIPhone() async throws {
        let item = try JSONDecoder().decode(
            BaseItemDto.self, from: Data(#"{"Id":"m1","Name":"Lighthouse","Type":"Movie","ProductionYear":2023}"#.utf8)
        )
        for layout in [MobilePlayerOverlayLayout.pad, .phone] {
            let overlay = MobilePlayerOverlay(
                viewModel: PlayerViewModel(), viewModes: VideoViewModeStore(), pictureInPicture: PictureInPictureModel(),
                item: item, isOffline: true, showsEpisodeNavigation: false, layout: layout,
                isVisible: .constant(true), playbackSpeed: .constant(1), onInteract: {}, onClose: {},
                fixedSnapshot: PlaybackSnapshot(current: 600, duration: 3600, isPlaying: true, rate: 1),
                fixedClock: Date(timeIntervalSince1970: 1_700_000_000)
            )
            let shown = try await show(ZStack { Color.gray.ignoresSafeArea(); overlay }, layout, until: ["Close Player", Self.clock])
            let close = try XCTUnwrap(shown["Close Player"]), clock = try XCTUnwrap(shown[Self.clock])
            if layout == .pad {
                XCTAssertGreaterThan(close.minX, clock.maxX, "iPad: not after the clock")
                XCTAssertEqual(close.maxX, page.maxX - layout.edgePadding, accuracy: 0.5, "iPad: not in the corner")
            } else {
                XCTAssertEqual(close.minX, page.minX + layout.edgePadding, accuracy: 0.5, "iPhone: not in the corner")
                XCTAssertGreaterThan(clock.minX, close.maxX, "iPhone")
            }
        }
    }

    func testTheLoadingAndErrorScreensCloseInTheSameCorner() async throws {
        for layout in [MobilePlayerOverlayLayout.pad, .phone] {
            for error in [nil, "The server can't be reached."] {
                let viewModel = PlayerViewModel()
                viewModel.isLoading = error == nil
                viewModel.errorMessage = error
                let screen = MobilePlayerLoadingView(viewModel: viewModel, layout: layout, onRetry: {}, onClose: {})
                let shown = try await show(screen, layout, until: ["Close", error ?? "Loading..."])
                let close = try XCTUnwrap(shown["Close"])
                let what = "\(layout), \(error ?? "loading")"
                // This screen fills the window, safe areas included.
                let bounds = try XCTUnwrap(window).bounds
                if layout == .pad {
                    XCTAssertEqual(close.maxX, bounds.maxX - 20, accuracy: 0.5, what)
                } else {
                    XCTAssertEqual(close.minX, 20, accuracy: 0.5, what)
                }
                XCTAssertEqual(close.minY, 20, accuracy: 0.5, what)
            }
        }
    }

    /// The Mac has the iPad's layout, and keeps the button where it was.
    func testTheMacClosesOnTheLeft() {
        XCTAssertFalse(MobilePlayerOverlayLayout.pad.closesOnTheRight(isMac: true))
        XCTAssertTrue(MobilePlayerOverlayLayout.pad.closesOnTheRight(isMac: false))
        XCTAssertFalse(MobilePlayerOverlayLayout.phone.closesOnTheRight(isMac: false))
    }

    // MARK: Helpers

    private static let clock = ClockTime.time(Date(timeIntervalSince1970: 1_700_000_000))

    /// The part of the window the controls keep to.
    private var page: CGRect { window?.safeAreaLayoutGuide.layoutFrame ?? .zero }

    /// Puts the view on screen and gives each label's place once `labels` are there.
    private func show(
        _ view: some View, _ layout: MobilePlayerOverlayLayout, until labels: [String]
    ) async throws -> [String: CGRect] {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window?.isHidden = true
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: layout == .pad ? CGSize(width: 1194, height: 834) : CGSize(width: 852, height: 393))
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        self.window = window
        var shown: [String: CGRect] = [:]
        for _ in 0..<100 {
            shown = places(in: window)
            if labels.allSatisfy({ shown[$0] != nil }) { return shown }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("10 seconds passed before \(labels) were on screen: \(shown)")
        return shown
    }

    private func places(in window: UIWindow) -> [String: CGRect] {
        var found: [String: CGRect] = [:]
        func look(at object: NSObject) {
            if object.isAccessibilityElement, let label = object.accessibilityLabel {
                found[label] = object.accessibilityFrame
                return
            }
            let elements = object.accessibilityElements ?? (0..<max(0, min(object.accessibilityElementCount(), 1000)))
                .compactMap { object.accessibilityElement(at: $0) }
            let views = (object as? UIView)?.subviews ?? []
            for child in elements.isEmpty ? views : elements { (child as? NSObject).map(look) }
        }
        look(at: window)
        return found
    }
}
