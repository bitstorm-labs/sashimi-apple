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
        JellyfinClient.testURLProtocolClasses = [AskedServer.self]
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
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
        for _ in 0..<600 where window?.rootViewController?.presentedViewController != nil { try await Task.sleep(for: .milliseconds(50)) }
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
    }

    // MARK: Helpers

    /// Ends the test: whatever comes next needs what isn't there.
    private struct NotShown: Error {}

    private func server(_ id: String, _ name: String, _ address: String) -> ServerDiscovery.DiscoveredServer {
        ServerDiscovery.DiscoveredServer(serverID: id, name: name, address: address, port: 8096)
    }

    private func open(
        found: [ServerDiscovery.DiscoveredServer], session: SessionManager = .shared, at address: String? = nil
    ) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        self.window = window
        let page = ServerConnectionView(prefillServerURL: address.flatMap(URL.init(string:)), findServers: { found })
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

    override static func canInit(with request: URLRequest) -> Bool {
        ["192.168.1.20", "found.stub"].contains(request.url?.host)
    }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil) else { return }
        Self.asked.append(url.absoluteString)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let answer = url.path == "/QuickConnect/Enabled" ? "true" : #"{"Secret":"s","Code":"482917","Authenticated":false}"#
        client?.urlProtocol(self, didLoad: Data(answer.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
