import SwiftUI
import XCTest
@testable import Sashimi

/// Menu on the mpv screen (hardware walk 2026-12-16): one press with the bar
/// up, the top row up, a menu open or mid-scrub closed the player, because
/// the full-screen cover's own Menu recognizer dismissed it alongside the
/// state machine. Menu must reach `MPVControlsState` at every level, and the
/// cover may only close through its `.exit` effect.
@MainActor
final class MPVMenuPressTests: XCTestCase {
    private var engine: FakePlaybackEngine!
    private var vm: PlayerViewModel!
    private var dismissals = 0

    override func setUp() async throws {
        engine = FakePlaybackEngine(kind: .mpv)
        engine.emit { $0.time = 100; $0.duration = 3600; $0.isPlaying = true }
        vm = PlayerViewModel(client: JellyfinClient(), reporter: ChannelPlaybackReporter())
        vm.engine = engine
        dismissals = 0
    }

    private struct Presenter: View {
        @State var shown = true
        let vm: PlayerViewModel
        let onDismiss: () -> Void
        var body: some View {
            Color.black.fullScreenCover(isPresented: $shown) {
                MPVPlayerSurface(viewModel: vm, onDismiss: onDismiss).ignoresSafeArea()
            }
        }
    }

    private func find(_ controller: UIViewController?) -> MPVPlayerViewController? {
        guard let controller else { return nil }
        if let host = controller as? MPVPlayerViewController { return host }
        for child in controller.children {
            if let host = find(child) { return host }
        }
        return find(controller.presentedViewController)
    }

    /// The surface as the app shows it, in a SwiftUI full-screen cover.
    private func presentInCover() async throws -> (MPVPlayerViewController, UIWindow) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let root = UIHostingController(rootView: Presenter(vm: vm) { [weak self] in self?.dismissals += 1 })
        window.rootViewController = root
        window.makeKeyAndVisible()
        for _ in 0..<100 {
            if let host = find(root), host.viewIfLoaded?.window != nil { return (host, window) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw XCTSkip("the cover never presented")
    }

    /// Every recognizer above the screen that acts on Menu (the cover's
    /// presentation controller has one) waits for the screen's own.
    func testThePresentationsMenuRecognizersWaitForTheScreens() async throws {
        let (host, window) = try await presentInCover()
        defer { window.isHidden = true }
        let ours = host.menuRouter.recognizer
        XCTAssertTrue(host.view.gestureRecognizers?.contains(ours) == true, "on the screen's own view")
        XCTAssertTrue(MPVMenuPressRouter.takesMenu(ours))
        var above: [UIGestureRecognizer] = []
        var view = host.view.superview
        while let current = view {
            above += (current.gestureRecognizers ?? []).filter(MPVMenuPressRouter.takesMenu)
            view = current.superview
        }
        XCTAssertFalse(above.isEmpty, "the cover dismisses on Menu by a recognizer above the screen")
        let delegate = try XCTUnwrap(ours.delegate)
        for other in above {
            XCTAssertEqual(
                delegate.gestureRecognizer?(ours, shouldBeRequiredToFailBy: other), true, "\(type(of: other))"
            )
        }
        XCTAssertEqual(delegate.gestureRecognizerShouldBegin?(ours), true)
    }

    /// A Menu press steps back one level; only the last one leaves, once.
    func testMenuPressStepsBackThroughTheStateMachine() {
        let host = MPVPlayerViewController(
            viewModel: vm, onDismiss: { [weak self] in self?.dismissals += 1 }, idleDelay: .seconds(60)
        )
        host.loadViewIfNeeded()
        host.send(.select)
        host.send(.up)
        XCTAssertEqual(host.controlsLevel, .topRow(open: nil))

        host.menuRouter.menuPressed()
        XCTAssertEqual(host.controlsLevel, .bar)
        host.menuRouter.menuPressed()
        XCTAssertEqual(host.controlsLevel, .hidden)
        XCTAssertEqual(dismissals, 0)
        host.menuRouter.menuPressed()
        host.menuRouter.menuPressed()
        XCTAssertEqual(dismissals, 1)
    }

    /// A station owns Menu (its banner and exit): the router stands aside.
    func testRouterStandsAsideWhileAStationOwnsMenu() {
        let host = MPVPlayerViewController(viewModel: vm, onDismiss: {}, idleDelay: .seconds(60))
        host.loadViewIfNeeded()
        host.canStepStation = { true }
        XCTAssertFalse(host.menuRouter.gestureRecognizerShouldBegin(host.menuRouter.recognizer))
        host.canStepStation = { false }
        XCTAssertTrue(host.menuRouter.gestureRecognizerShouldBegin(host.menuRouter.recognizer))
    }

    func testOnlyMenuRecognizersAreMadeToWait() {
        let router = MPVMenuPressRouter {}
        let select = UITapGestureRecognizer()
        select.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        XCTAssertFalse(router.gestureRecognizer(router.recognizer, shouldBeRequiredToFailBy: select))
        XCTAssertFalse(router.gestureRecognizer(router.recognizer, shouldBeRequiredToFailBy: router.recognizer))
    }
}
