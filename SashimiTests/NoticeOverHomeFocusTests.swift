import SwiftUI
import UIKit
import XCTest
@testable import Sashimi

/// Signing in as another Plex account adds a server, and a notice says so over
/// the Home of that server, which is still loading (#1151). Home's first card
/// has to have focus once the notice has closed: it came back with nothing
/// highlighted.
@MainActor
final class NoticeOverHomeFocusTests: XCTestCase {
    private let defaultsKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName", "homeScreenRowOrder"]
    private var savedDefaults: [String: Any] = [:]
    private var savedRows: [HomeRowConfig] = []
    private var manager = SessionManager(restoreOnLaunch: false, suppressRestore: true)
    private var window: SteeredWindow?
    /// The app's own windows, put away while the test's is up.
    private var appWindows: [UIWindow] = []
    private let views = "GET /Users/u1/Views"
    /// What the library's row lists. Without an answer it offers Retry, and no cards.
    private let latest = "GET /Users/u1/Items"

    override func setUp() async throws {
        try await super.setUp()
        savedDefaults = UserDefaults.standard.dictionaryWithValues(forKeys: defaultsKeys)
        savedRows = HomeScreenSettings.shared.rowConfigs
        UserDefaults.standard.removeObject(forKey: "homeScreenRowOrder")
        HomeScreenSettings.shared.rowConfigs = []
        JellyfinRouteStub.reset()
        let films = (1...6).map { #"{"Id":"film\#($0)","Name":"Film \#($0)","Type":"Movie","BackdropImageTags":["t"]}"# }.joined(separator: ",")
        JellyfinRouteStub.routes = [
            "POST /Users/AuthenticateByName": (200, #"{"User":{"Id":"u1","Name":"me"},"AccessToken":"t","ServerId":"s"}"#),
            "GET /Playback/BitrateTest": (200, String(repeating: "0", count: 1_100_000)),
            views: (200, #"{"Items":[{"Id":"l1","Name":"Films","CollectionType":"movies"}]}"#),
            latest: (200, #"{"Items":[\#(films)],"TotalRecordCount":6}"#),
            "GET /Users/u1/Items/Latest": (200, "[\(films)]"),
            "GET /Shows/NextUp": (200, #"{"Items":[],"TotalRecordCount":0}"#),
            "GET /Users/u1/Items/Resume": (200, #"{"Items":[\#(films)],"TotalRecordCount":6}"#)
        ]
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        manager = SessionManager(restoreOnLaunch: false, suppressRestore: true)
        try await manager.login(serverURL: XCTUnwrap(URL(string: "http://notice.example")), username: "me", password: "pw")
    }

    override func tearDown() async throws {
        window?.rootViewController?.dismiss(animated: false)
        window?.rootViewController = nil
        appWindows.forEach { $0.isHidden = false }
        appWindows = []
        window?.isHidden = true
        for server in manager.servers { await manager.removeServer(id: server.id) }
        await manager.lastSessionRevocation?.value
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.remakeSessionsForTesting()
        JellyfinRouteStub.reset()
        HomeScreenSettings.shared.rowConfigs = savedRows
        for key in defaultsKeys { UserDefaults.standard.set(savedDefaults[key] is NSNull ? nil : savedDefaults[key], forKey: key) }
        try await super.tearDown()
    }

    func testHomeLoadsUnderTheNotice() async throws {
        try await showNotice()
        try await wait("Home has loaded under it") { self.hasRows }
        // Its cards and the hero are drawn, and ask for focus in vain.
        try await Task.sleep(for: .seconds(3))
        try await closeNotice()
        try await assertACardTakesFocus()
    }

    /// Long enough for the hero to move on by itself, which asks for focus again.
    func testTheNoticeStaysOpenForALongTime() async throws {
        try await showNotice()
        try await wait("Home has loaded under it") { self.hasRows }
        try await Task.sleep(for: .seconds(20))
        XCTAssertNotNil(notice, "nothing under it closes it")
        try await closeNotice()
        try await assertACardTakesFocus()
    }

    func testHomeLoadsAfterTheNoticeHasClosed() async throws {
        for route in [views, latest, "GET /Users/u1/Items/Latest", "GET /Users/u1/Items/Resume"] { JellyfinRouteStub.delays[route] = 5 }
        try await showNotice()
        XCTAssertFalse(hasRows)
        try await closeNotice()
        try await wait("Home has loaded") { self.hasRows }
        try await assertACardTakesFocus()
    }

    /// The notice counts as closed when it starts to close, and cards can't
    /// take focus before it has gone (#1185).
    func testTheNoticeTakesLongToClose() async throws {
        try await showNotice()
        try await wait("Home has loaded under it") { self.hasRows }
        try await Task.sleep(for: .seconds(1))
        window?.layer.speed = 0.1
        manager.plexServerAddedSeparately = nil
        try await Task.sleep(for: .seconds(1))
        XCTAssertNotNil(notice, "still closing, well after Home was told")
        window?.layer.speed = 1
        try await wait("the notice has closed") { self.notice == nil }
        try await assertACardTakesFocus()
    }

    /// No notice: nothing to continue watching, and the one row there is gets
    /// its films long after the hero has its picture (#1185).
    func testTheFirstCardComesLongAfterTheHero() async throws {
        JellyfinRouteStub.routes["GET /Users/u1/Items/Resume"] = (200, #"{"Items":[],"TotalRecordCount":0}"#)
        JellyfinRouteStub.delays[latest] = 4
        try showHome()
        try await wait("the row asks for its films") { self.rowAsksForItsFilms }
        try await Task.sleep(for: .seconds(2))
        try await assertACardTakesFocus()
    }

    /// The viewer goes to another section while Home has its hero but no card
    /// yet, without a move command. Home's first card must not take focus from there.
    func testTheFirstCardLeavesAViewerInAnotherSectionAlone() async throws {
        JellyfinRouteStub.routes["GET /Users/u1/Items/Resume"] = (200, #"{"Items":[],"TotalRecordCount":0}"#)
        JellyfinRouteStub.delays[latest] = 5
        try showHome()
        try await wait("the row asks for its films") { self.rowAsksForItsFilms }
        let home = try await settledSideMenuFocus()

        let window = try XCTUnwrap(window)
        let rows = focusItems(under: window).filter { $0.frame.minX < 120 && $0.frame.width > 20 }
        let below = try XCTUnwrap(
            rows.filter { $0.frame.minY > home.maxY }.min { $0.frame.minY < $1.frame.minY }?.item,
            "the row under Home, at \(home), among \(rows.map(\.frame))")
        window.target = below
        window.setNeedsFocusUpdate()
        window.updateFocusIfNeeded()
        window.target = nil
        try await wait("another section is chosen") { self.focusedFrame.minX < 120 && self.focusedFrame.minY > home.maxY }
        let section = focusedFrame.minY

        // Its films come within five seconds.
        for _ in 0..<140 {
            try await Task.sleep(for: .milliseconds(50))
            let now = focusedFrame
            guard now.minX < 120, abs(now.minY - section) < 60 else { return XCTFail("focus went to \(now)") }
        }
    }

    // MARK: - Helpers

    /// The app as it is when the sign-in has closed: a new server's Home and,
    /// at once, the notice over it.
    private func showNotice() async throws {
        manager.plexServerAddedSeparately = "Home"
        try showHome()
        try await wait("the notice is up") { self.notice != nil }
    }

    private func showHome() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = SteeredWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(rootView: ContentView().environmentObject(manager))
        window.makeKeyAndVisible()
        self.window = window
        // The app itself is signed out, and its first sign-in button could keep
        // the focus: a window can't take it from another, only be given it (#1263).
        appWindows = scene.windows.filter { $0 !== window && !$0.isHidden && $0.windowLevel == .normal }
        appWindows.forEach { $0.isHidden = true }
    }

    /// Where the side menu's focus is, once it has stayed there for half a
    /// second: the menu opens as it gets focus.
    private func settledSideMenuFocus() async throws -> CGRect {
        var last = CGRect.null
        var unchanged = 0
        try await wait("the side menu has focus while Home loads") {
            let now = self.focusedFrame
            // With nothing focused, the engine doesn't always look by itself.
            if now.isNull { self.window?.setNeedsFocusUpdate() }
            unchanged = now.minX < 120 && now == last ? unchanged + 1 : 0
            last = now
            return unchanged >= 10
        }
        return last
    }

    /// What OK does.
    private func closeNotice() async throws {
        manager.plexServerAddedSeparately = nil
        try await wait("the notice has closed") { self.notice == nil }
    }

    private var notice: UIAlertController? {
        window?.rootViewController?.presentedViewController as? UIAlertController
    }

    /// Its rows get their settings from the libraries, once those are there.
    private var hasRows: Bool { !HomeScreenSettings.shared.rowConfigs.isEmpty }

    /// By then the hero has its picture. The episodes played last, which Home
    /// asks for first, come from the same address.
    private var rowAsksForItsFilms: Bool {
        JellyfinRouteStub.requests("GET", "/Users/u1/Items").contains { $0.query["IncludeItemTypes"] == "Movie" }
    }

    /// Without a press. The rail is 120 points wide, and the strip beside it,
    /// which shows nothing when it has focus, is 6.
    private func assertACardTakesFocus(line: UInt = #line) async throws {
        var focused = CGRect.null
        for _ in 0..<200 {
            focused = focusedFrame
            if focused.minX >= 120, focused.width > 100 { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("no card has focus, but what is at \(focused)", line: line)
    }

    /// Null while nothing in the test's window has focus: the windows share
    /// one focus, and another's is not Home's.
    private var focusedFrame: CGRect {
        guard let window, let item = UIFocusSystem.focusSystem(for: window)?.focusedItem, isInside(window, item),
              let space = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace else { return .null }
        return space.convert(item.frame, to: window)
    }

    /// SwiftUI's focused items are not views, so walk up from them.
    private func isInside(_ window: UIWindow, _ item: any UIFocusItem) -> Bool {
        var environment: (any UIFocusEnvironment)? = item
        while let current = environment {
            if let view = current as? UIView { return view === window || view.isDescendant(of: window) }
            environment = current.parentFocusEnvironment
        }
        return false
    }

    /// Everything that can take focus, with where it is on screen.
    private func focusItems(under window: UIWindow) -> [(item: any UIFocusItem, frame: CGRect)] {
        var found: [(item: any UIFocusItem, frame: CGRect)] = []
        var seen = Set<ObjectIdentifier>()
        func visit(_ environment: any UIFocusEnvironment) {
            guard seen.insert(ObjectIdentifier(environment)).inserted else { return }
            if let container = environment.focusItemContainer {
                let space = container.coordinateSpace
                for item in container.focusItems(in: space.convert(window.bounds, from: window)) {
                    if item.canBecomeFocused { found.append((item, space.convert(item.frame, to: window))) }
                    visit(item)
                }
            }
            (environment as? UIView)?.subviews.forEach(visit)
        }
        visit(window)
        return found
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out: \(what)")
    }
}

/// Moves focus without a remote: a focus update goes to `target`.
private final class SteeredWindow: UIWindow {
    weak var target: (any UIFocusItem)?

    override var preferredFocusEnvironments: [any UIFocusEnvironment] {
        target.map { [$0] } ?? super.preferredFocusEnvironments
    }
}
