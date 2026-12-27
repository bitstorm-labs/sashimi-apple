import SwiftUI
import XCTest
@testable import SashimiMobile

/// Finding Jellyfin servers on the network (#1209), on a network made up here.
@MainActor
final class LocalServerFinderTests: XCTestCase {
    private let finder = LocalServerFinder()

    override func tearDown() async throws { finder.stop() }

    // MARK: Which addresses

    func testAHomeNetworksAddressesAreAsked() {
        let addresses = Self.subnet("192.168.1.42", "255.255.255.0").addresses
        XCTAssertEqual(addresses.count, 254)
        XCTAssertEqual(addresses.first, "192.168.1.1")
        XCTAssertEqual(addresses.last, "192.168.1.254")
        // On a Mac, the server can be on the same machine.
        XCTAssertTrue(addresses.contains("192.168.1.42"))
    }

    func testASmallNetworkIsAskedNoFurther() {
        let addresses = Self.subnet("172.20.10.2", "255.255.255.240").addresses
        XCTAssertEqual(addresses.count, 14)
        XCTAssertEqual(addresses.first, "172.20.10.1")
        XCTAssertEqual(addresses.last, "172.20.10.14")
        XCTAssertEqual(Self.subnet("10.0.0.1", "255.255.255.255").addresses, [])
    }

    func testOnALargeNetworkOnlyTheAddressesAroundThisDeviceAreAsked() {
        let addresses = Self.subnet("10.1.37.5", "255.0.0.0").addresses
        XCTAssertEqual(addresses.count, 254)
        XCTAssertTrue(addresses.allSatisfy { $0.hasPrefix("10.1.37.") }, "\(addresses)")
    }

    // MARK: The search

    func testAServerIsListedOnceAtTheAddressThatAnswered() async {
        let network = StubNetwork { address in
            switch address {
            // The advertised address is often one for outside the home.
            case "192.168.1.20": .reply(Self.reply("one", "Living Room", "http://jellyfin.example.com:9096"))
            // A copy of it, with its server ID. The port is one for https.
            case "192.168.1.21": .reply(Self.reply("one", "Living Room", "https://jellyfin.example.com:8920"))
            case "192.168.1.30": .reply(Self.reply("two", "Attic", "http://192.168.1.30/jellyfin"))
            case "192.168.1.40": .reply(Data("not Jellyfin".utf8))
            default: .nothing
            }
        }
        await search(network)

        XCTAssertEqual(finder.state, .finished)
        XCTAssertEqual(
            finder.servers.map { "\($0.name) \($0.id)" }.sorted(),
            ["Attic 192.168.1.30:8096/jellyfin", "Living Room 192.168.1.20:9096", "Living Room 192.168.1.21:8096"])
        XCTAssertEqual(network.asked.count, 254)
        XCTAssertEqual(network.pauses, 254, "every address is followed by a pause")
    }

    func testOffWiFiNothingIsAsked() async {
        let network = StubNetwork(subnets: []) { _ in .nothing }
        await search(network)
        XCTAssertEqual(finder.state, .noNetwork)
        XCTAssertEqual(network.asked, [])
    }

    func testAtMostTwoNetworksAreSearched() async {
        let network = StubNetwork(subnets: ["192.168.1.2", "192.168.2.2", "192.168.3.2"].map { Self.subnet($0, "255.255.255.0") }) { _ in .nothing }
        await search(network)
        XCTAssertEqual(network.asked.count, 508)
        XCTAssertFalse(network.asked.contains { $0.hasPrefix("192.168.3.") })
    }

    // MARK: The system's question

    func testARefusalStopsTheSearch() async {
        let network = StubNetwork { _ in .notAllowed }
        // The first answer is in before the next address is asked.
        network.onPause = { [finder] in while await finder.state == .searching, !Task.isCancelled { await Task.yield() } }
        await search(network)
        XCTAssertEqual(finder.state, .notAllowed)
        XCTAssertEqual(network.asked.count, 1)
    }

    /// The system refuses at once and asks the person meanwhile.
    func testAllowingItInTheSystemsQuestionFinishesTheSearch() async {
        let network = StubNetwork { _ in .notAllowed }
        await search(network)
        finder.appIsInFront(false, on: network.asNetwork)
        network.answer = { $0 == "192.168.1.20" ? .reply(Self.reply("one", "Living Room", nil)) : .nothing }
        finder.appIsInFront(true, on: network.asNetwork)
        await searchEnds()
        XCTAssertEqual(finder.servers.map(\.name), ["Living Room"])
    }

    /// Or it lets the addresses go unanswered until the person has decided.
    func testASearchBehindTheSystemsQuestionIsDoneAgain() async {
        let network = StubNetwork { _ in .nothing }
        finder.start(on: network.asNetwork)
        finder.appIsInFront(false, on: network.asNetwork)
        await searchEnds()
        network.answer = { $0 == "192.168.1.20" ? .reply(Self.reply("one", "Living Room", nil)) : .nothing }
        finder.appIsInFront(true, on: network.asNetwork)
        await searchEnds()
        XCTAssertEqual(finder.servers.map(\.name), ["Living Room"])
    }

    func testComingBackToTheAppNeverStartsASearchNobodyAskedFor() async {
        let network = StubNetwork { _ in .notAllowed }
        finder.appIsInFront(false, on: network.asNetwork)
        finder.appIsInFront(true, on: network.asNetwork)
        XCTAssertEqual(finder.state, .idle)

        // Nor one the page has moved on from.
        await search(network)
        finder.stop()
        finder.appIsInFront(false, on: network.asNetwork)
        finder.appIsInFront(true, on: network.asNetwork)
        XCTAssertEqual(finder.state, .idle)
    }

    // MARK: Helpers

    private func search(_ network: StubNetwork) async {
        finder.start(on: network.asNetwork)
        await searchEnds()
    }

    private func searchEnds(line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(60)
        while finder.state == .searching {
            guard ContinuousClock.now < deadline else { return XCTFail("still searching after a minute", line: line) }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    nonisolated static func subnet(_ address: String, _ mask: String) -> LocalSubnet {
        func number(_ text: String) -> UInt32 { text.split(separator: ".").reduce(0) { $0 << 8 | (UInt32($1) ?? 0) } }
        return LocalSubnet(address: number(address), mask: number(mask))
    }

    nonisolated static func reply(_ id: String, _ name: String, _ address: String?) -> Data {
        Data(#"{"Id":"\#(id)","Name":"\#(name)"\#(address.map { #","Address":"\#($0)""# } ?? "")}"#.utf8)
    }
}

/// The add-server page itself, on screen and read the way VoiceOver reads it.
@MainActor
final class FindServersPageTests: XCTestCase {
    private var window: UIWindow?
    private let find = "Find Servers on Network"

    /// SwiftUI describes its views only to a running assistive technology or
    /// UI test. This is the switch a UI test turns on.
    private static let describesViews: Bool = {
        guard let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let symbol = dlsym(library, "_AXSSetAutomationEnabled") else { return false }
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(1)
        return true
    }()

    override func setUp() async throws {
        XCTAssertTrue(Self.describesViews, "no way to read the page")
        FoundServer.asked = []
        JellyfinClient.testURLProtocolClasses = [FoundServer.self]
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        JellyfinClient.testURLProtocolClasses = []
    }

    func testNothingIsAskedBeforeTheTapAndPickingAServerOnlyFillsInItsAddress() async throws {
        let network = StubNetwork { address in
            address == "192.168.1.20" ? .reply(LocalServerFinderTests.reply("one", "Living Room", nil)) : .nothing
        }
        for width in [393, 820] as [CGFloat] {
            network.reset()
            FoundServer.asked = []
            try await open(network, width: width)
            try await see(find)
            keepPicture("\(Int(width))-before")
            XCTAssertEqual(network.lookups, 0, "\(width): looked at the network before the tap")

            try await tap(find)
            try await see("Living Room")
            XCTAssertEqual(network.lookups, 1, "\(width)")
            XCTAssertEqual(try field().text, "", "\(width): filled in without being picked")

            try await tap("Living Room")
            try await wait("the address is filled in") { (try? field().text) == "http://192.168.1.20:8096" }
            keepPicture("\(Int(width))-picked")
            XCTAssertEqual(FoundServer.asked, [], "\(width): connected by itself")
            XCTAssertNil(element("Username"), "\(width): went on by itself")
        }
    }

    func testServersWithOneNameSaySo() async throws {
        let network = StubNetwork { address in
            switch address {
            case "192.168.1.20": .reply(LocalServerFinderTests.reply("one", "Living Room", nil))
            case "192.168.1.21": .reply(LocalServerFinderTests.reply("two", "Living Room", nil))
            case "192.168.1.30": .reply(LocalServerFinderTests.reply("three", "Cabin", nil))
            case "192.168.1.40": .reply(LocalServerFinderTests.reply("four", "Attic", nil))
            default: .nothing
            }
        }
        let saved = [("Living Room", "https://jellyfin.example.com", "one"), ("Cabin", "https://cabin.example.com", "other")].map {
            ServerConfig(id: $0.0, name: $0.0, url: URL(string: $0.1) ?? URL(fileURLWithPath: "/"), username: "me", userId: "u", jellyfinID: $0.2)
        }
        let session = SessionManager(restoreOnLaunch: false, initialServers: saved)
        for width in [393, 820] as [CGFloat] {
            try await open(network, width: width, session: session)
            try await tap(find)
            try await see("Attic")
            keepPicture("\(Int(width))-same-names")
            func said(_ start: String) -> [String] { labels().filter { $0.hasPrefix(start) } }
            let rooms = said("Living Room")
            XCTAssertEqual(rooms.count, 2, "\(labels())")
            XCTAssertTrue(rooms.allSatisfy { $0.contains("Another server here has the same name") }, "\(rooms)")
            XCTAssertEqual(rooms.filter { $0.contains("at jellyfin.example.com, but a different server") }.count, 1, "\(rooms)")
            XCTAssertEqual(rooms.filter { $0.contains("Same name as your saved server at jellyfin.example.com") }.count, 2, "\(rooms)")
            XCTAssertEqual(said("Cabin").filter { $0.contains("at cabin.example.com, but a different server") }.count, 1)
            XCTAssertFalse(said("Attic").contains { $0.contains("ame name") })
        }
    }

    // MARK: Quick Connect

    func testTheCodePageShowsWhichServerItIsFor() async throws {
        for width in [393, 820] as [CGFloat] {
            try await open(StubNetwork { _ in .nothing }, width: width, at: "http://found.stub:8096")
            try await tap("Use Quick Connect")
            // Not on the home network and not https: asked first, as for a password.
            try await see("found.stub is not on your home network and doesn't use https, so your sign-in would travel unencrypted.")
            XCTAssertFalse(FoundServer.asked.contains { $0.contains("Initiate") }, "asked for a code before the answer")
            try await tap("Sign In Anyway")
            try await see("4, 8, 2, 9, 1, 7")
            try await see("Sign in to http://found.stub:8096")
            try await see("Unencrypted connection")
            keepPicture("\(Int(width))-code-http")
            FoundServer.asked = []
        }
    }

    /// Quick Connect sends no password, so a yes to it doesn't cover one.
    func testAYesToQuickConnectIsNoneToSendingThePassword() async throws {
        try await open(StubNetwork { _ in .nothing }, at: "http://found.stub:8096", username: "me")
        try await tap("Use Quick Connect")
        try await see("found.stub is not on your home network and doesn't use https, so your sign-in would travel unencrypted.")
        try await tap("Sign In Anyway")
        try await see("4, 8, 2, 9, 1, 7")
        // The page's own Cancel, above, only leaves the page.
        try await wait("the code can be left") { elements().last { $0.accessibilityLabel == "Cancel" }?.accessibilityActivate() == true }
        try await see("Use Quick Connect")
        try await wait("somebody can sign in") {
            elements().last { $0.accessibilityLabel == "Sign In" && $0.accessibilityTraits.contains(.button) }?.accessibilityActivate() == true
        }
        try await see("found.stub is not on your home network and doesn't use https, so your password would travel unencrypted.")
        XCTAssertFalse(FoundServer.asked.contains { $0.contains("Authenticate") }, "sent before the answer")
    }

    func testTheExampleAddressIsNoLink() async throws {
        try await open(StubNetwork { _ in .nothing })
        try await see("Example: https://jellyfin.example.com")
        XCTAssertEqual(element("Example: ")?.accessibilityTraits.contains(.link), false)
        XCTAssertFalse(elements().contains { $0.accessibilityTraits.contains(.link) }, "\(labels())")
        let colors = try colors(in: XCTUnwrap(element("Example: ")).accessibilityFrame)
        XCTAssertTrue(colors.contains { $0.red > 90 }, "nothing is drawn there")
        XCTAssertFalse(colors.contains { $0.blue > $0.red + 60 }, "in the color of a link")
        keepPicture("example")
    }

    func testAServerAtHomeNeedsNoWarning() async throws {
        try await open(StubNetwork { _ in .nothing }, at: "http://192.168.1.20:8096")
        try await tap("Use Quick Connect")
        try await see("4, 8, 2, 9, 1, 7")
        try await see("Sign in to http://192.168.1.20:8096")
        XCTAssertNil(element("Unencrypted connection"))
        keepPicture("393-code")
    }

    func testAnAddressCanBeTypedWhenTheNetworkIsRefused() async throws {
        try await open(StubNetwork { _ in .notAllowed })
        try await tap(find)
        try await see("Sashimi isn't allowed on your local network. Allow it in Settings, or type the server's address above.")
        keepPicture("refused")

        let field = try field()
        field.becomeFirstResponder()
        field.insertText("http://found.stub:8096")
        try await wait("Connect can be used") { element("Connect")?.accessibilityTraits.contains(.notEnabled) == false }
        try await tap("Connect")
        try await see("Sign In")
        XCTAssertEqual(FoundServer.asked.first, "http://found.stub:8096/System/Info/Public")
    }

    func testFindingNothingSaysSoAndPointsToTheAddressField() async throws {
        try await open(StubNetwork { _ in .nothing })
        try await tap(find)
        try await see("No servers found on your network. Type the server's address above.")
        keepPicture("nothing")
    }

    func testOffWiFiThePageSaysWhereItCanLook() async throws {
        try await open(StubNetwork(subnets: []) { _ in .nothing })
        try await tap(find)
        try await see("Sashimi can only look for servers on Wi-Fi or a wired network. Type the server's address above.")
    }

    // MARK: Helpers

    /// Ends the test: whatever comes next needs what isn't there.
    private struct NotShown: Error {}

    /// `address`: past the address page, at a saved server's sign-in.
    private func open(
        _ network: StubNetwork, width: CGFloat = 393, session: SessionManager = .shared, at address: String? = nil,
        username: String? = nil
    ) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window?.isHidden = true
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 852)
        window.rootViewController = UIHostingController(rootView: NavigationStack {
            MobileAuthView(onCancel: {}, prefillServerURL: address.flatMap(URL.init(string:)), prefillUsername: username, localNetwork: network.asNetwork)
                .navigationBarTitleDisplayMode(.inline)
        }.environmentObject(session).preferredColorScheme(.dark))
        window.makeKeyAndVisible()
        self.window = window
    }

    private func wait(_ what: String, line: UInt = #line, until isTrue: () -> Bool) async throws {
        for _ in 0..<600 {
            if isTrue() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("30 seconds passed before \(what). On screen: \(labels())", line: line)
        throw NotShown()
    }

    private func see(_ label: String, line: UInt = #line) async throws {
        try await wait("\"\(label)\" was there", line: line) { element(label) != nil }
    }

    private func tap(_ label: String, line: UInt = #line) async throws {
        try await see(label, line: line)
        XCTAssertEqual(element(label)?.accessibilityActivate(), true, "\"\(label)\" can't be tapped", line: line)
    }

    private func element(_ label: String) -> NSObject? {
        elements().first { $0.accessibilityLabel?.hasPrefix(label) == true }
    }

    private func labels() -> [String] { elements().compactMap(\.accessibilityLabel) }

    /// Everything with a label. A form's rows are elements without one, and
    /// what they hold is found through their views.
    private func elements() -> [NSObject] {
        var found: [NSObject] = []
        var seen = Set<ObjectIdentifier>()
        func look(at object: NSObject) {
            guard seen.insert(ObjectIdentifier(object)).inserted else { return }
            if object.isAccessibilityElement, object.accessibilityLabel?.isEmpty == false { return found.append(object) }
            let elements = object.accessibilityElements ?? (0..<max(0, min(object.accessibilityElementCount(), 1000)))
                .compactMap { object.accessibilityElement(at: $0) }
            let views: [Any] = (object as? UIView)?.subviews ?? []
            for child in elements + views { (child as? NSObject).map(look) }
        }
        window.map(look)
        return found
    }

    private func field() throws -> UITextField {
        func find(in view: UIView) -> UITextField? {
            (view as? UITextField) ?? view.subviews.lazy.compactMap(find).first
        }
        return try XCTUnwrap(window.flatMap(find), "no address field")
    }

    private func colors(in frame: CGRect) throws -> [(red: Int, blue: Int)] {
        let window = try XCTUnwrap(window)
        let width = Int(frame.width), height = Int(frame.height)
        let picture = UIGraphicsImageRenderer(bounds: frame).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(try XCTUnwrap(picture.cgImage), in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return stride(from: 0, to: bytes.count, by: 4).map { (Int(bytes[$0]), Int(bytes[$0 + 2])) }
    }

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
            try? image.pngData()?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("find-servers-\(name).png"))
        }
    }
}

/// A network where every address gives the answer it is told to.
private final class StubNetwork: @unchecked Sendable {
    @Locked var answer: @Sendable (String) -> LocalAnswer
    @Locked var onPause: @Sendable () async -> Void = { await Task.yield() }
    @Locked private(set) var asked: [String] = []
    @Locked private(set) var pauses = 0
    /// How often the device's own networks were looked up.
    @Locked private(set) var lookups = 0
    private let subnets: [LocalSubnet]

    init(
        subnets: [LocalSubnet] = [LocalServerFinderTests.subnet("192.168.1.42", "255.255.255.0")],
        answer: @escaping @Sendable (String) -> LocalAnswer
    ) {
        self.subnets = subnets
        _answer = Locked(wrappedValue: answer)
    }

    func reset() {
        asked = []
        pauses = 0
        lookups = 0
    }

    var asNetwork: LocalNetwork {
        LocalNetwork(
            subnets: {
                self.lookups += 1
                return self.subnets
            },
            ask: { address, _ in
                self.asked.append(address)
                return self.answer(address)
            },
            pause: {
                self.pauses += 1
                await self.onPause()
            }
        )
    }
}

/// Counts what the page asks of a server, and answers as one.
private final class FoundServer: URLProtocol {
    @Locked static var asked: [String] = []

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
        let code = #"{"Secret":"s","Code":"482917","Authenticated":false}"#
        let answer = switch url.path {
        case "/QuickConnect/Enabled": "true"
        case "/QuickConnect/Initiate", "/QuickConnect/Connect": code
        default: #"{"Id":"one","ServerName":"Living Room","Version":"10.11.0"}"#
        }
        client?.urlProtocol(self, didLoad: Data(answer.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
