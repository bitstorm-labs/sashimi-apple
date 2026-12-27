import SwiftUI
import XCTest
@testable import Sashimi

/// Picking a server from those found on the network, on Apple TV's sign-in
/// page as VoiceOver reads it.
@MainActor
final class FindServersTVTests: XCTestCase {
    private var window: UIWindow?

    override func setUp() async throws {
        XCTAssertTrue(ScreenReader.isOn, "no way to read the page")
        AskedServer.asked = []
        AskedServer.held = nil
        JellyfinClient.testURLProtocolClasses = [AskedServer.self]
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        AskedServer.held = nil
        JellyfinClient.testURLProtocolClasses = []
    }

    func testAPickedServerIsNotAskedAnythingBeforeSomebodySignsIn() async throws {
        try await open(found: [server("one", "Living Room", "192.168.1.20")])
        try await tap("Find Servers on Network")
        try await tap("Living Room")
        // It is offered without having asked, and well after a typed address would be.
        try await see("Sign in with Quick Connect")
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(AskedServer.asked, [])
        try await seeFocus(on: "Username")
        keepPicture("picked")

        try await tap("Sign in with Quick Connect")
        try await see("4, 8, 2, 9, 1, 7")
        try await see("Sign in to http://192.168.1.20:8096")
        XCTAssertNil(element("Unencrypted connection"), "it is at home")
        XCTAssertEqual(AskedServer.asked.first, "http://192.168.1.20:8096/QuickConnect/Initiate")
        keepPicture("code")
    }

    func testTheCodePageShowsWhichServerItIsFor() async throws {
        try await open(found: [], at: "http://found.stub:8096")
        try await tap("Sign in with Quick Connect")
        // Not on the home network and not https: asked first, as for a password.
        try await see("found.stub is not on your home network and doesn't use https, so your sign-in would travel unencrypted.")
        XCTAssertFalse(AskedServer.asked.contains { $0.contains("Initiate") }, "asked for a code before the answer")
        keepPicture("question")
        try choose("Sign In Anyway")
        try await see("4, 8, 2, 9, 1, 7")
        try await see("Sign in to http://found.stub:8096")
        try await see("Unencrypted connection")
        try await questionIsGone()
        keepPicture("code-http")
    }

    func testServersWithOneNameSaySoAndEverythingStaysOnScreen() async throws {
        let saved = ServerConfig(
            id: "a", name: "Living Room", url: try XCTUnwrap(URL(string: "https://jellyfin.example.com")), username: "me", userId: "u", jellyfinID: "one")
        try await open(
            found: [
                server("one", "Living Room", "192.168.1.20"), server("two", "Living Room", "192.168.1.21"),
                server("three", "Attic", "192.168.1.30"), server("four", "Cabin", "192.168.1.40"),
            ],
            session: SessionManager(restoreOnLaunch: false, initialServers: [saved]))
        try await tap("Find Servers on Network")
        try await see("Living Room")
        keepPicture("same-names")
        let rooms = labels().filter { $0.hasPrefix("Living Room") }
        XCTAssertEqual(rooms.count, 2, "\(labels())")
        XCTAssertTrue(rooms.allSatisfy { $0.contains("Another server here has the same name") }, "\(rooms)")
        XCTAssertEqual(rooms.filter { $0.contains("at jellyfin.example.com, but a different server") }.count, 1, "\(rooms)")

        // They take the place of the fields below, and give it back.
        XCTAssertNil(element("Connect"))
        let screen = try XCTUnwrap(window).bounds
        for label in ["Find Servers on Network", "Living Room", "Cancel"] {
            let frame = try XCTUnwrap(element(label), label).accessibilityFrame
            XCTAssertTrue(screen.contains(frame), "\(label) at \(frame)")
        }
        try await tap("Cancel")
        try await see("Connect")
        XCTAssertNil(element("Living Room"))
        try await seeFocus(on: "Username")
    }

    func testMenuClosesTheListAndNotThePage() async throws {
        try await open(found: [server("one", "Living Room", "192.168.1.20")])
        try await tap("Find Servers on Network")
        try await see("Living Room")
        try await pressMenu()
        try await see("Connect")
        XCTAssertNil(element("Living Room"))
        try await seeFocus(on: "Username")
    }

    // MARK: Servers found late

    func testServersFoundLateDontTakeThePasswordAway() async throws {
        let search = try LateSearch([server("one", "Living Room", "192.168.1.20")])
        try await open(search, at: "http://192.168.1.20:8096", username: "me")
        try await tap("Find Servers on Network")
        try enter("secret", into: "Password")
        try await search.end()
        XCTAssertNil(element("Living Room"))
        XCTAssertNotNil(element("Connect"))

        // Asked for again, they are shown.
        try await tap("Find Servers on Network")
        try await see("Living Room")
    }

    func testServersFoundLateDontHideASignInUnderWay() async throws {
        let search = try LateSearch([server("one", "Living Room", "192.168.1.20")])
        try await open(
            search, session: SessionManager(restoreOnLaunch: false, initialServers: []), at: "http://192.168.1.20:8096", username: "me")
        try await tap("Find Servers on Network")
        AskedServer.held = "/Users/AuthenticateByName"
        try await tap("Connect")
        try await see("Cancel")
        try await search.end()
        XCTAssertNil(element("Living Room"))
        XCTAssertNotNil(element("Cancel"), "no way out: \(labels())")
        XCTAssertEqual(element("Find Servers on Network")?.accessibilityTraits.contains(.notEnabled), true, "it would hide Cancel")
        try await tap("Cancel")
        try await see("Connect")
    }

    func testServersFoundLateDontComeUpAfterQuickConnect() async throws {
        let search = try LateSearch([server("one", "Living Room", "192.168.1.20")])
        try await open(search, at: "http://192.168.1.20:8096")
        try await see("Sign in with Quick Connect")
        try await tap("Find Servers on Network")
        try await tap("Sign in with Quick Connect")
        try await see("4, 8, 2, 9, 1, 7")
        try await search.end()
        try await tap("Cancel")
        try await see("Connect")
        XCTAssertNil(element("Living Room"))
        try await seeFocus(on: "Sign in with Quick Connect")
    }

    // MARK: Unencrypted

    /// Quick Connect sends no password, so a yes to it doesn't cover one.
    func testAYesToQuickConnectIsNoneToSendingThePassword() async throws {
        try await open(
            LateSearch([]), session: SessionManager(restoreOnLaunch: false, initialServers: []), at: "http://found.stub:8096", username: "me")
        try await tap("Sign in with Quick Connect")
        try await see("found.stub is not on your home network and doesn't use https, so your sign-in would travel unencrypted.")
        try choose("Sign In Anyway")
        try await see("4, 8, 2, 9, 1, 7")
        try await questionIsGone()
        try await tap("Cancel")
        try await tap("Connect")
        try await see("found.stub is not on your home network and doesn't use https, so your password would travel unencrypted.")
        XCTAssertFalse(AskedServer.asked.contains { $0.contains("Authenticate") }, "sent before the answer")
    }

    func testTheExampleAddressIsNoLink() async throws {
        try await open(found: [])
        try await see("Connect")
        let placeholder = try XCTUnwrap(field("Server Address").attributedPlaceholder)
        var looks: [NSDictionary] = []
        placeholder.enumerateAttributes(in: NSRange(location: 0, length: placeholder.length)) { attributes, _, _ in
            XCTAssertNil(attributes[.link])
            looks.append(attributes as NSDictionary)
        }
        XCTAssertEqual(Set(looks).count, 1, "the address looks unlike the words before it: \(looks)")
        XCTAssertFalse(try field("Server Address").accessibilityTraits.contains(.link))
    }

    // MARK: Helpers

    /// Ends the test: whatever comes next needs what isn't there.
    private struct NotShown: Error {}

    private func server(_ id: String, _ name: String, _ address: String) throws -> ServerDiscovery.DiscoveredServer {
        try XCTUnwrap(ServerDiscovery.DiscoveredServer(serverID: id, name: name, address: address, port: 8096))
    }

    /// A search whose answer is in as soon as it is asked for, or only at its `end`.
    @MainActor
    private final class LateSearch {
        private let servers: [ServerDiscovery.DiscoveredServer]
        private var waiting: CheckedContinuation<Void, Never>?
        private var hasEnded: Bool

        init(_ servers: [ServerDiscovery.DiscoveredServer], isLate: Bool = true) {
            self.servers = servers
            hasEnded = !isLate
        }

        func answer() async -> [ServerDiscovery.DiscoveredServer] {
            if !hasEnded { await withCheckedContinuation { waiting = $0 } }
            return servers
        }

        /// Returns once the page has had time to show it.
        func end() async throws {
            for _ in 0..<600 where waiting == nil { try await Task.sleep(for: .milliseconds(50)) }
            hasEnded = true
            try XCTUnwrap(waiting, "nobody searched").resume()
            waiting = nil
            try await Task.sleep(for: .seconds(1))
        }
    }

    private func open(
        found: [ServerDiscovery.DiscoveredServer], session: SessionManager = .shared, at address: String? = nil
    ) async throws {
        try await open(LateSearch(found, isLate: false), session: session, at: address)
    }

    private func open(
        _ search: LateSearch, session: SessionManager = .shared, at address: String? = nil, username: String? = nil
    ) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        self.window = window
        let page = ServerConnectionView(prefillServerURL: address.flatMap(URL.init(string:)), prefillUsername: username, findServers: { await search.answer() })
        try await ScreenReader.present(page.environmentObject(session), in: window)
    }

    private func see(_ label: String, line: UInt = #line) async throws {
        for _ in 0..<600 {
            if element(label) != nil { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("\"\(label)\" never came. On screen: \(labels())", line: line)
        throw NotShown()
    }

    private func tap(_ label: String, line: UInt = #line) async throws {
        try await see(label, line: line)
        XCTAssertEqual(element(label)?.accessibilityActivate(), true, "\"\(label)\" can't be pressed", line: line)
    }

    /// Presses a button of the question on screen. On Apple TV its buttons
    /// answer to the remote only.
    private func choose(_ title: String, line: UInt = #line) throws {
        let question = try XCTUnwrap(window?.rootViewController?.presentedViewController as? UIAlertController, line: line)
        let action = try XCTUnwrap(question.actions.first { $0.title == title }, line: line)
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        let handler = try XCTUnwrap(action.value(forKey: "handler"), line: line)
        unsafeBitCast(handler as AnyObject, to: Handler.self)(action)
    }

    private func questionIsGone() async throws {
        for _ in 0..<600 where window?.rootViewController?.presentedViewController != nil { try await Task.sleep(for: .milliseconds(50)) }
    }

    private func shownField(_ placeholder: String) -> UITextField? {
        func find(in view: UIView) -> UITextField? {
            if let field = view as? UITextField, field.placeholder?.hasPrefix(placeholder) == true { return field }
            return view.subviews.lazy.compactMap(find).first
        }
        return window.flatMap(find)
    }

    private func field(_ placeholder: String) throws -> UITextField {
        try XCTUnwrap(shownField(placeholder), "no field \"\(placeholder)\"")
    }

    private func enter(_ text: String, into placeholder: String) throws {
        let field = try field(placeholder)
        field.text = text
        field.sendActions(for: .editingChanged)
    }

    private func seeFocus(on label: String, line: UInt = #line) async throws {
        var focused = CGRect.null
        for _ in 0..<200 {
            if let window, let item = UIFocusSystem.focusSystem(for: window)?.focusedItem,
               let space = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace {
                focused = space.convert(item.frame, to: window)
                if let frame = shownField(label).map({ $0.convert($0.bounds, to: window) }) ?? element(label)?.accessibilityFrame, focused.contains(CGPoint(x: frame.midX, y: frame.midY)) { return }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("\(label) hasn't the focus, but what is at \(focused)", line: line)
    }

    /// Menu on the remote, for whatever on the page listens to it.
    private func pressMenu() async throws {
        func listeners(in view: UIView) -> [UIGestureRecognizer] {
            (view.gestureRecognizers ?? []).filter { $0.allowedPressTypes.contains(NSNumber(value: UIPress.PressType.menu.rawValue)) }
                + view.subviews.flatMap(listeners)
        }
        // Once the page has settled: what listens is put in with the list.
        try await Task.sleep(for: .seconds(1))
        let press = MenuPress(), event = MenuPressEvent()
        press.pressedIn = window
        press.pressedOn = window.flatMap { UIFocusSystem.focusSystem(for: $0)?.focusedItem as? UIResponder }
        event.press = press
        let listeners = try listeners(in: XCTUnwrap(window))
        XCTAssertFalse(listeners.isEmpty, "nothing listens to Menu")
        press.listeners = listeners
        for listener in listeners { listener.pressesBegan([press], with: event) }
        try await Task.sleep(for: .milliseconds(100))
        press.currentPhase = .ended
        for listener in listeners { listener.pressesEnded([press], with: event) }
    }

    private final class MenuPress: UIPress {
        var currentPhase = UIPress.Phase.began
        weak var pressedIn: UIWindow?
        weak var pressedOn: UIResponder?
        var listeners: [UIGestureRecognizer] = []
        override var type: UIPress.PressType { .menu }
        override var phase: UIPress.Phase { currentPhase }
        override var window: UIWindow? { pressedIn }
        override var responder: UIResponder? { pressedOn }
        override var gestureRecognizers: [UIGestureRecognizer]? { listeners }
        override var force: CGFloat { 1 }
        override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
    }

    private final class MenuPressEvent: UIPressesEvent {
        var press: UIPress?
        override var allPresses: Set<UIPress> { Set([press].compactMap { $0 }) }
        override func presses(for gesture: UIGestureRecognizer) -> Set<UIPress> { allPresses }
        override var type: UIEvent.EventType { .presses }
        override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
    }

    private func element(_ label: String) -> NSObject? {
        window.flatMap { ScreenReader.elements(in: $0).first { $0.accessibilityLabel?.hasPrefix(label) == true } }
    }

    private func labels() -> [String] { window.map { ScreenReader.elements(in: $0).compactMap(\.accessibilityLabel) } ?? [] }

    private func keepPicture(_ name: String) {
        guard let window else { return }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"] {
            try? image.pngData()?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("find-servers-tv-\(name).png"))
        }
    }
}

/// Counts what the page asks of a server, and answers as one with Quick Connect.
private final class AskedServer: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [String] = []
    static var asked: [String] {
        get { lock.withLock { log } }
        set { lock.withLock { log = newValue } }
    }

    /// The path whose answer doesn't come.
    nonisolated(unsafe) private static var heldPath: String?
    static var held: String? {
        get { lock.withLock { heldPath } }
        set { lock.withLock { heldPath = newValue } }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        ["192.168.1.20", "found.stub"].contains(request.url?.host)
    }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil) else { return }
        Self.asked.append(url.absoluteString)
        if url.path == Self.held { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let answer = url.path == "/QuickConnect/Enabled" ? "true" : #"{"Secret":"s","Code":"482917","Authenticated":false}"#
        client?.urlProtocol(self, didLoad: Data(answer.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
