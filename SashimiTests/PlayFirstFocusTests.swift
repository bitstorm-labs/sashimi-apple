import SwiftUI
import XCTest
@testable import Sashimi

/// A series' and a season's page open with the focus on Play, before the
/// server has said which episode that is (#1166).
@MainActor
final class PlayFirstFocusTests: XCTestCase {
    private var window: UIWindow?
    private var savedServer: String?
    private var focusObserver: (any NSObjectProtocol)?
    /// Where each item was, from the left, as it got the focus.
    private var focusMoves: [CGFloat] = []
    /// What the last look at the focus saw, for a failure's message.
    private var lastSeen = "no look yet"

    override func setUp() async throws {
        savedServer = UserDefaults.standard.string(forKey: "serverURL")
        UserDefaults.standard.set("http://play.stub", forKey: "serverURL")
        PlayServer.reset()
        JellyfinClient.testURLProtocolClasses = [PlayServer.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        await JellyfinClient.shared.configure(
            serverURL: try XCTUnwrap(URL(string: "http://play.stub")), accessToken: "t", userId: "u1"
        )
    }

    override func tearDown() async throws {
        if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        PlayServer.answer()
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.clearCredentials()
        await JellyfinClient.shared.remakeSessionsForTesting()
        UserDefaults.standard.set(savedServer, forKey: "serverURL")
    }

    func testASeriesOpensOnPlayAndStaysThere() async throws {
        let window = try open("Series")
        try await waitUntil("Play has the focus before the episode is known") { self.focus(in: window) == .play }
        PlayServer.answer()
        try await waitUntil("the episodes are asked for") { PlayServer.episodesAnswered }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(focus(in: window), .play)
    }

    func testASeasonOpensOnPlayAndStaysThere() async throws {
        let window = try open("Season")
        try await waitUntil("Play has the focus before the episode is known") { self.focus(in: window) == .play }
        PlayServer.answer()
        try await waitUntil("the episodes are asked for") { PlayServer.episodesAnswered }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(focus(in: window), .play)
    }

    /// Play used to go away here, and a second quick press then landed on
    /// Shuffle.
    func testAFullyWatchedSeriesKeepsPlayAndTheFocus() async throws {
        PlayServer.isWatched = true
        let window = try open("Series")
        try await waitUntil("Play has the focus before the episode is known") { self.focus(in: window) == .play }
        focusMoves = []
        PlayServer.answer()
        try await waitUntil("the episodes are asked for") { PlayServer.episodesAnswered }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(focus(in: window), .play)
        XCTAssertEqual(focusMoves, [], "the focus never left Play")
    }

    /// Back before the page has loaded: no news about it on the page behind.
    func testLeavingBeforeTheLoadFailsShowsNoMessage() async throws {
        ToastManager.shared.dismiss()
        let window = try open("Series")
        try await waitUntil("the page asks for the show") { PlayServer.wasAsked("/Users/u1/Items/s1") }
        window.rootViewController = UIViewController()
        try await Task.sleep(for: .seconds(1))
        XCTAssertNil(ToastManager.shared.currentToast)
    }

    func testLeavingWhileTheEpisodesLoadShowsNoMessage() async throws {
        try await assertLeavingShowsNoMessage(from: "Series", whileLoading: "/Shows/s1/Episodes")
    }

    func testLeavingAnEpisodeWhileItLoadsShowsNoMessage() async throws {
        try await assertLeavingShowsNoMessage(from: "Episode", whileLoading: "/Shows/s1/Seasons")
    }

    private func assertLeavingShowsNoMessage(from type: String, whileLoading path: String) async throws {
        ToastManager.shared.dismiss()
        PlayServer.held = path
        PlayServer.answer()
        let window = try open(type)
        try await waitUntil("the page asks for \(path)") { PlayServer.wasAsked(path) }
        window.rootViewController = UIViewController()
        try await Task.sleep(for: .seconds(1))
        XCTAssertNil(ToastManager.shared.currentToast)
    }

    /// The page hands the focus on while Play is still there. Left to tvOS,
    /// it would move after Play is gone, to a button already in Play's place.
    func testWithNothingToPlayThePageHandsTheFocusOn() async throws {
        PlayServer.isEmpty = true
        let window = try open("Series")
        try await waitUntil("Play has the focus before the episode is known") { self.focus(in: window) == .play }
        focusMoves = []
        PlayServer.answer()
        try await waitUntil("the next button has the focus, in Play's place") {
            self.focus(in: window) == .other(isFirst: true)
        }
        XCTAssertEqual(focusMoves.count, 1, "one move, to the next button")
        XCTAssertGreaterThan(try XCTUnwrap(focusMoves.last), 100, "Play was still in first place")
    }

    // MARK: Support

    private enum Focus: Equatable {
        /// The row's one white button, in first place.
        case play
        case other(isFirst: Bool)
    }

    private func open(_ type: String) throws -> UIWindow {
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(PlayServer.item(type).utf8))
        return try show(MediaDetailView(item: item))
    }

    private func show(_ page: some View) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(rootView: page)
        focusObserver = NotificationCenter.default.addObserver(
            forName: UIFocusSystem.didUpdateNotification, object: nil, queue: nil
        ) { [weak self] note in
            let key = UIFocusSystem.focusUpdateContextUserInfoKey
            guard let context = note.userInfo?[key] as? UIFocusUpdateContext else { return }
            MainActor.assumeIsolated {
                guard let self, let item = context.nextFocusedItem, let frame = self.frame(of: item, in: window) else { return }
                self.focusMoves.append(frame.minX)
            }
        }
        window.makeKeyAndVisible()
        self.window = window
        return window
    }

    private func focus(in window: UIWindow) -> Focus? {
        window.setNeedsFocusUpdate()
        window.updateFocusIfNeeded()
        guard let item = UIFocusSystem.focusSystem(for: window)?.focusedItem, let frame = frame(of: item, in: window) else {
            lastSeen = "nothing"
            return nil
        }
        // Inside the pill's leading end, before its icon. The frame is in the
        // page's scroll view, which leaves out the TV's side safe area.
        let leading = frame.minX + window.safeAreaInsets.left
        let color = color(at: CGPoint(x: leading + 14, y: frame.midY), in: window)
        let isWhite = color.allSatisfy { $0 > 230 }
        lastSeen = "\(type(of: item)) at \(frame), color \(color)"
        let isFirst = frame.minX < 100
        return isWhite && isFirst ? .play : .other(isFirst: isFirst)
    }

    private func frame(of item: any UIFocusItem, in window: UIWindow) -> CGRect? {
        let container = (item as UIFocusEnvironment).parentFocusEnvironment?.focusItemContainer ?? window.focusItemContainer
        return container?.coordinateSpace.convert(item.frame, to: window)
    }

    /// Red, green and blue of one point of the whole window's picture.
    private func color(at point: CGPoint, in window: UIWindow) -> [UInt8] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let shot = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let image = shot.cgImage?.cropping(to: CGRect(x: point.x.rounded(), y: point.y.rounded(), width: 1, height: 1)),
              let context = CGContext(
                data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return [0, 0, 0] }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Array(pixel[0..<3])
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<50 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("5 seconds passed before: \(what). Focus: \(lastSeen)")
    }
}

/// A show of one season, whose answers wait until the test lets them go.
private final class PlayServer: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = (isOpen: false, isEmpty: false, isWatched: false, held: "", asked: Set<String>(), episodesAnswered: false)
    private var isStopped = false

    static var isEmpty: Bool {
        get { lock.withLock { state.isEmpty } }
        set { lock.withLock { state.isEmpty = newValue } }
    }
    static var isWatched: Bool {
        get { lock.withLock { state.isWatched } }
        set { lock.withLock { state.isWatched = newValue } }
    }
    /// A path that gets no answer.
    static var held: String {
        get { lock.withLock { state.held } }
        set { lock.withLock { state.held = newValue } }
    }
    static func wasAsked(_ path: String) -> Bool { lock.withLock { state.asked.contains(path) } }
    static var episodesAnswered: Bool { lock.withLock { state.episodesAnswered } }

    static func reset() { lock.withLock { state = (false, false, false, "", [], false) } }
    static func answer() { lock.withLock { state.isOpen = true } }

    static func item(_ type: String) -> String {
        if type == "Episode" {
            return #"{"Id":"e1","Name":"Episode 1","Type":"Episode","SeriesId":"s1","SeasonId":"season1","IndexNumber":1,"ParentIndexNumber":1}"#
        }
        return type == "Season"
            ? #"{"Id":"season1","Name":"Season 1","Type":"Season","SeriesId":"s1","SeriesName":"Show","IndexNumber":1}"#
            : #"{"Id":"s1","Name":"Show","Type":"Series"}"#
    }

    private static func list(_ items: [String]) -> String {
        #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(items.count)}"#
    }

    private static func body(for path: String) -> String? {
        switch path {
        case "/Users/u1/Items/s1": return item("Series")
        case "/Users/u1/Items/e1": return item("Episode")
        case "/Users/u1/Items/season1": return item("Season")
        case "/Shows/NextUp": return list(isEmpty || isWatched || held.isEmpty ? [] : [item("Episode")])
        case "/Shows/s1/Seasons": return list(isEmpty ? [] : [item("Season")])
        case "/Shows/s1/Episodes":
            lock.withLock { state.episodesAnswered = true }
            let isWatched = isWatched
            return list(isEmpty ? [] : (1...3).map {
                #"{"Id":"e\#($0)","Name":"Episode \#($0)","Type":"Episode","SeriesId":"s1","SeasonId":"season1","IndexNumber":\#($0),"ParentIndexNumber":1,"UserData":{"Played":\#(isWatched)}}"#
            })
        default: return nil
        }
    }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "play.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.withLock { _ = Self.state.asked.insert(request.url?.path ?? "") }
        answerWhenOpen()
    }

    private func answerWhenOpen() {
        guard !Self.lock.withLock({ isStopped }) else { return }
        guard Self.lock.withLock({ Self.state.isOpen && Self.state.held != request.url?.path }) else {
            // On the loading thread, whose run loop URLSession keeps going.
            perform(#selector(retry), with: nil, afterDelay: 0.05)
            return
        }
        guard let url = request.url else { return }
        let body = Self.body(for: url.path)
        guard let response = HTTPURLResponse(
            url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: nil
        ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    @objc private func retry() { answerWhenOpen() }

    override func stopLoading() { Self.lock.withLock { isStopped = true } }
}
