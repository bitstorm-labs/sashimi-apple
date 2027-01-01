import SwiftUI
import XCTest
@testable import Sashimi

/// The Watchlist's Available Only / Show All button on the real Apple TV page:
/// what it leaves on screen, and that it keeps the focus (#1267).
@MainActor
final class WatchlistFilterPageTests: XCTestCase {
    private let list = "GET /SashimiLists/Watchlist"
    private var window: SteeredWindow?
    private var savedFilter: String?
    private var savedServer: String?
    /// The app's own windows, put away while the test's is up.
    private var appWindows: [UIWindow] = []

    override func setUp() async throws {
        XCTAssertTrue(ScreenReader.isOn, "no way to read the page")
        savedFilter = UserDefaults.standard.string(forKey: "watchlistFilter")
        savedServer = UserDefaults.standard.string(forKey: "serverURL")
        UserDefaults.standard.removeObject(forKey: "watchlistFilter")
        UserDefaults.standard.set("http://filter.stub", forKey: "serverURL")
        JellyfinRouteStub.reset()
        JellyfinRouteStub.routes["GET /SashimiLists/Config"] = (200, "{}")
        JellyfinRouteStub.routes["GET /Users/u1/Items"] = (200, #"""
        {"Items":[{"Id":"i1","Name":"Harbour Lights","Type":"Movie","ProductionYear":2024},
                  {"Id":"i2","Name":"Night Ferry","Type":"Movie","ProductionYear":2025}],"TotalRecordCount":2}
        """#)
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        await JellyfinClient.shared.configure(
            serverURL: try XCTUnwrap(URL(string: "http://filter.stub")), accessToken: "t", userId: "u1")
        WatchlistStore.shared.reset()
    }

    override func tearDown() async throws {
        appWindows.forEach { $0.isHidden = false }
        appWindows = []
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        JellyfinRouteStub.reset()
        await SashimiListsFeatures.shared.refresh() // no Add for the tests after these
        WatchlistStore.shared.reset()
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.clearCredentials()
        await JellyfinClient.shared.remakeSessionsForTesting()
        UserDefaults.standard.set(savedFilter, forKey: "watchlistFilter")
        UserDefaults.standard.set(savedServer, forKey: "serverURL")
    }

    /// The Spotlight goes from a title to request to one to play, so the
    /// button before this one is replaced too.
    func testPressingItKeepsTheFocusAndLeavesOutWhatTheServerLacks() async throws {
        serve([missing("m1", "Paper Moons"), onServer("a", "Harbour Lights", "i1"), missing("m2", "Glass Orchard"),
               onServer("b", "Night Ferry", "i2")])
        try await open(WatchlistPageView())
        try await see("Available Only")
        try await see("WATCHLIST · 4 TITLES")
        // The page is still moving Add over for the buttons that came before it.
        try await waitUntil("it is between the Spotlight's button and Add") {
            let row = ["Sign in to Requests", "Available Only", "Add"].compactMap { self.element($0)?.accessibilityFrame.minX }
            return row.count == 3 && row[0] < row[1] && row[1] < row[2]
        }
        try await keepPicture("watchlist-tv-all")

        try await moveFocus(to: "Available Only")
        try press("Available Only")
        try await see("WATCHLIST · 2 OF 4 TITLES")
        try await see("Play")
        try await staysFocused("Show All")
        XCTAssertNil(poster("Paper Moons"))
        XCTAssertNil(poster("Glass Orchard"))
        XCTAssertNotNil(poster("Harbour Lights"))
        XCTAssertNotNil(poster("Night Ferry"))
        try await keepPicture("watchlist-tv-available")

        try press("Show All")
        try await see("WATCHLIST · 4 TITLES")
        try await staysFocused("Available Only")
        XCTAssertNotNil(poster("Paper Moons"))
        XCTAssertNotNil(element("Play"), "the Spotlight stays on Harbour Lights")
    }

    func testWithNothingAvailableShowAllHasTheFocus() async throws {
        UserDefaults.standard.set("available", forKey: "watchlistFilter")
        serve([missing("m1", "Paper Moons"), missing("m2", "Glass Orchard")])
        try await open(WatchlistPageView())
        try await see("Nothing on your Watchlist is on this server yet.")
        try await staysFocused("Show All")
        try await keepPicture("watchlist-tv-nothing-available")

        // Now there is nothing to tell apart, but the focus is on the button.
        try press("Show All")
        try await see("WATCHLIST · 2 TITLES")
        try await staysFocused("Available Only")
        XCTAssertNotNil(poster("Paper Moons"))
        try await moveFocus(to: "Add")
        try await waitUntil("the button goes once the focus has left it") { self.element("Available Only") == nil }
        try await staysFocused("Add")
    }

    func testWithNothingAvailableTheRailsPageStartsOnShowAll() async throws {
        UserDefaults.standard.set("available", forKey: "watchlistFilter")
        JellyfinRouteStub.delays[list] = 1 // something else has the focus first
        serve([missing("m1", "Paper Moons")])
        try await open(BesideARail())
        try await see("Nothing on your Watchlist is on this server yet.")
        try await staysFocused("Show All")

        try await moveFocus(to: "Rail")
        try press("Rail")
        try await staysFocused("Show All")
    }

    func testTheFocusGoesToShowAllWhenTheLastPosterGoes() async throws {
        UserDefaults.standard.set("available", forKey: "watchlistFilter")
        // More than once: it failed only now and then.
        for _ in 0..<5 {
            serve([missing("m1", "Paper Moons"), onServer("a", "Harbour Lights", "i1"), onServer("b", "Night Ferry", "i2")])
            WatchlistStore.shared.reset()
            try await open(BesideARail())
            try await waitUntil("the posters are there") { self.poster("Night Ferry") != nil }
            try await moveFocus(toWhatIs: "Night Ferry") { self.poster("Night Ferry") }
            // The page knows by then, as it does long before a viewer's next reload.
            try await waitUntil("the Spotlight shows it") { self.element("Harbour Lights") == nil && self.element("Night Ferry") != nil }

            serve([missing("m1", "Paper Moons"), missing("a", "Harbour Lights"), missing("b", "Night Ferry")])
            await WatchlistStore.shared.refresh()

            try await see("Nothing on your Watchlist is on this server yet.")
            try await staysFocused("Show All")
        }
    }

    // MARK: - The page

    /// The page as the rail shows it, in the rail's focus scope.
    private struct BesideARail: View {
        @Namespace private var scope
        @Environment(\.resetFocus) private var resetFocus

        var body: some View {
            HStack {
                // What Right from the rail does.
                Button("Rail") { resetFocus(in: scope) }
                WatchlistPageView(onBackAtRoot: {}, focusNamespace: scope)
            }
            .focusScope(scope)
        }
    }

    private func onServer(_ id: String, _ title: String, _ item: String) -> String {
        #"{"id":"\#(id)","type":"Movie","title":"\#(title)","year":2024,"tmdbId":"1\#(id.count)","itemId":"\#(item)"}"#
    }

    private func missing(_ id: String, _ title: String) -> String {
        #"{"id":"\#(id)","type":"Movie","title":"\#(title)","year":2023,"tmdbId":"2\#(id.count)"}"#
    }

    private func serve(_ entries: [String]) {
        JellyfinRouteStub.routes[list] = (200, #"{"cardDismissed":true,"entries":[\#(entries.joined(separator: ","))]}"#)
    }

    private func open(_ page: some View) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = self.window
        previous?.isHidden = true
        previous?.rootViewController = nil
        let window = SteeredWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        self.window = window
        try await ScreenReader.present(page, in: window)
        // One of its buttons could keep the focus, which the windows share.
        appWindows += scene.windows.filter { $0 !== window && $0 !== previous && !$0.isHidden && $0.windowLevel == .normal }
        appWindows.forEach { $0.isHidden = true }
    }

    // MARK: - Reading and pressing

    private func element(_ label: String) -> NSObject? {
        window.flatMap { ScreenReader.elements(in: $0).first { $0.accessibilityLabel == label } }
    }

    private func poster(_ title: String) -> NSObject? {
        window.flatMap {
            ScreenReader.elements(in: $0).first {
                $0.accessibilityLabel?.hasPrefix(title) == true && $0.accessibilityTraits.contains(.button)
            }
        }
    }

    private func see(_ label: String, line: UInt = #line) async throws {
        try await waitUntil("\"\(label)\" is on screen", line: line) { self.element(label) != nil }
    }

    private func press(_ label: String, line: UInt = #line) throws {
        XCTAssertTrue(try XCTUnwrap(element(label), label, line: line).accessibilityActivate(), "\(label) can't be pressed", line: line)
    }

    private struct NotReached: Error {}

    private func waitUntil(_ what: String, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        let labels = window.map { ScreenReader.elements(in: $0).compactMap(\.accessibilityLabel) } ?? []
        XCTFail("Never happened: \(what). Focus: \(focusedFrame). On screen: \(labels)", line: line)
        throw NotReached()
    }

    // MARK: - Focus

    private var focusedFrame: CGRect {
        guard let window, let item = UIFocusSystem.focusSystem(for: window)?.focusedItem,
              let space = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace else { return .null }
        return space.convert(item.frame, to: window)
    }

    private func hasFocus(_ element: NSObject?) -> Bool {
        guard let frame = element?.accessibilityFrame, !frame.isEmpty else { return false }
        return focusedFrame.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// It has the focus, and still does a second later.
    private func staysFocused(_ label: String, line: UInt = #line) async throws {
        try await waitUntil("\(label) has the focus", line: line) { self.hasFocus(self.element(label)) }
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            guard hasFocus(element(label)) else {
                XCTFail("\(label) lost the focus to what is at \(focusedFrame)", line: line)
                throw NotReached()
            }
        }
    }

    private func moveFocus(to label: String, line: UInt = #line) async throws {
        try await moveFocus(toWhatIs: label, line: line) { self.element(label) }
    }

    /// Looks for it again each time: the page may still be moving it.
    private func moveFocus(toWhatIs name: String, line: UInt = #line, _ find: () -> NSObject?) async throws {
        let window = try XCTUnwrap(window)
        defer { window.target = nil }
        try await waitUntil("the focus moved to \(name)", line: line) {
            guard let frame = find()?.accessibilityFrame else { return false }
            if self.hasFocus(find()) { return true }
            let center = CGPoint(x: frame.midX, y: frame.midY)
            guard let item = self.focusItems(under: window).first(where: { $0.frame.contains(center) })?.item else { return false }
            window.target = item
            window.setNeedsFocusUpdate()
            window.updateFocusIfNeeded()
            window.target = nil
            return self.hasFocus(find())
        }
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

    private func keepPicture(_ name: String) async throws {
        guard let window else { return }
        try await Task.sleep(for: .seconds(1)) // what just changed fades in
        let picture = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: picture)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"] {
            try? picture.pngData()?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
    }
}

/// Moves focus without a remote: a focus update goes to `target`.
private final class SteeredWindow: UIWindow {
    weak var target: (any UIFocusItem)?

    override var preferredFocusEnvironments: [any UIFocusEnvironment] {
        target.map { [$0] } ?? super.preferredFocusEnvironments
    }
}
