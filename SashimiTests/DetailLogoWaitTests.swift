import Nuke
import SwiftUI
import XCTest
#if os(tvOS)
@testable import Sashimi
#else
@testable import SashimiMobile
#endif

/// A logo that is slow, missing, or never comes: the image session waits up to
/// two minutes for a server it can't reach. Runs in both apps.
@MainActor
final class DetailLogoWaitTests: XCTestCase {
    private var stage: LogoStage!
    private var loader: HeldLoader { stage.loader }

    override func setUp() async throws { stage = LogoStage() }
    override func tearDown() async throws { stage.close() }

    // MARK: - Slow

    func testTheTitleShowsWhileTheLogoKeepsThePageWaiting() async throws {
        try show()
        try await waitUntil("the title shows") { self.stage.showsTitle }
    }

    func testALateLogoReplacesTheTitleWithoutMovingThePage() async throws {
        try show()
        try await waitUntil("the title shows") { self.stage.showsTitle }

        loader.finish(with: try XCTUnwrap(LogoStage.logoData))
        try await waitUntil("the logo shows") { self.stage.showsLogo }

        XCTAssertFalse(stage.showsTitle)
        XCTAssertEqual(Set(heights.values), [100])
    }

    /// The common case: no title flashes up before a logo that is on time, and
    /// the wait ends with it (a long title behind it would stretch the page).
    func testALogoOnTimeEndsTheWait() async throws {
        try show(title: String(repeating: "A Very Long Title ", count: 8))
        try await waitUntil("the logo is asked for") { self.loader.isAsked }
        XCTAssertFalse(stage.showsTitle)

        loader.finish(with: try XCTUnwrap(LogoStage.logoData))
        try await waitUntil("the logo shows") { self.stage.showsLogo }
        try await Task.sleep(for: .seconds(4))
        XCTAssertFalse(stage.showsTitle)
        XCTAssertEqual(Set(heights.values), [100])
    }

    /// The full item brings the logo's tag, and with it another address for
    /// the same logo: neither the wait nor the title starts over.
    func testANewAddressForTheSameLogoKeepsTheWaitGoing() async throws {
        try show()
        // Always less than the wait apart.
        for tag in 0..<10 where !stage.showsTitle {
            logo.url = try address(tag: "t\(tag)")
            try await Task.sleep(for: .seconds(1))
        }
        XCTAssertTrue(stage.showsTitle, "10 seconds, and every new address started the wait over")
    }

    func testANewAddressForTheSameLogoKeepsTheTitle() async throws {
        try show()
        try await waitUntil("the title shows") { self.stage.showsTitle }

        logo.url = try address(tag: "new")
        try await waitUntil("the new address is asked") { self.loader.asked.contains { $0.hasSuffix("tag=new") } }
        for _ in 0..<5 {
            XCTAssertTrue(stage.showsTitle)
            try await Task.sleep(for: .milliseconds(100))
        }

        loader.finish(with: try XCTUnwrap(LogoStage.logoData))
        try await waitUntil("the logo shows") { self.stage.showsLogo }
        XCTAssertEqual(Set(heights.values), [100])
    }

    /// A page covered before the wait is over waits again when it is back.
    func testAWaitCutShortStartsAgainWithThePage() async throws {
        try show()
        try await waitUntil("the logo is asked for") { self.loader.isAsked }
        let page = try XCTUnwrap(stage.window?.rootViewController)
        stage.window?.rootViewController = UIViewController()
        try await Task.sleep(for: .seconds(4))

        stage.window?.rootViewController = page
        XCTAssertFalse(stage.showsTitle)
        try await waitUntil("the title shows") { self.stage.showsTitle }
    }

    // MARK: - Missing

    func testALogoTheServerDoesNotHaveMovesNothing() async throws {
        try show()
        try await waitUntil("the logo is asked for") { self.loader.isAsked }
        loader.fail(status: 404)
        try await waitUntil("the title shows") { self.stage.showsTitle }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(Set(heights.values), [100])
    }

    /// Back from a season's page.
    func testComingBackToAMissingLogoShowsTheTitleAtOnce() async throws {
        try show()
        try await waitUntil("the logo is asked for") { self.loader.isAsked }
        loader.fail(status: 404)
        try await waitUntil("the title shows") { self.stage.showsTitle }

        let page = try XCTUnwrap(stage.window?.rootViewController)
        stage.window?.rootViewController = UIViewController()
        try await Task.sleep(for: .milliseconds(500))
        stage.window?.rootViewController = page
        try await Task.sleep(for: .milliseconds(500))

        XCTAssertTrue(stage.showsTitle)
        XCTAssertEqual(loader.asked.count, 1, "asked once a session")
        XCTAssertEqual(Set(heights.values), [100])
    }

    /// The same title opened again: no request, and no space held for nothing.
    func testAMissingLogoIsRememberedForTheNextPage() async throws {
        try show()
        try await waitUntil("the logo is asked for") { self.loader.isAsked }
        loader.fail(status: 404)
        try await waitUntil("the title shows") { self.stage.showsTitle }

        heights.values = []
        try show()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(stage.showsTitle)
        XCTAssertEqual(loader.asked.count, 1)
        XCTAssertLessThan(try XCTUnwrap(heights.values.last), 100)
    }

    /// A server that was away may have the logo after all.
    func testAFailedConnectionIsNotRemembered() async throws {
        try show()
        try await waitUntil("the logo is asked for") { self.loader.isAsked }
        loader.fail(status: 503)
        try await waitUntil("the title shows") { self.stage.showsTitle }

        try show()
        try await waitUntil("the logo is asked for again") { self.loader.asked.count == 2 }
    }

    /// Refresh Metadata may have brought the logo: the open page asks as well.
    func testAMetadataRefreshAsksForTheLogoOnTheOpenPage() async throws {
        try show()
        try await waitUntil("the logo is asked for") { self.loader.isAsked }
        loader.fail(status: 404)
        try await waitUntil("the title shows") { self.stage.showsTitle }
        try await Task.sleep(for: .milliseconds(300))

        DetailLogo.forgetMissing()
        try await waitUntil("the logo is asked for again") { self.loader.asked.count == 2 }
        XCTAssertTrue(stage.showsTitle)

        loader.finish(with: try XCTUnwrap(LogoStage.logoData))
        try await waitUntil("the logo shows") { self.stage.showsLogo }
        XCTAssertEqual(Set(heights.values), [100])
    }

    // MARK: - Cached

    /// A logo from the memory cache is there from the first frame. The full item
    /// then says there is none: its space stays, so nothing moves.
    func testACachedLogoThatIsGoneMovesNothing() async throws {
        let cache = ImageCache()
        ImagePipeline.shared = ImagePipeline { [loader] in
            $0.dataLoader = loader
            $0.imageCache = cache
        }
        let picture = try XCTUnwrap(UIImage(data: try XCTUnwrap(LogoStage.logoData)))
        ImagePipeline.shared.cache.storeCachedImage(
            ImageContainer(image: picture), for: ImageRequest(url: try address()), caches: .memory
        )
        try show()
        try await waitUntil("the logo shows") { self.stage.showsLogo }
        XCTAssertFalse(loader.isAsked)

        logo.url = nil
        try await waitUntil("the title shows") { self.stage.showsTitle }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(Set(heights.values), [100])
    }

    // MARK: - Helpers

    private final class Logo: ObservableObject {
        @Published var url: URL?
        init(url: URL?) { self.url = url }
    }

    /// Every height the logo has had.
    private final class Heights {
        var values: [CGFloat] = []
    }

    private struct Page: View {
        @ObservedObject var logo: Logo
        let title: String
        let heights: Heights

        var body: some View {
            ScrollView {
                DetailLogo(
                    id: "movie", url: logo.url, serverID: nil, maxSize: CGSize(width: 300, height: 100),
                    title: title, font: .system(size: 40, weight: .bold), color: Color(red: 1, green: 0, blue: 0)
                )
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [heights] in heights.values.append($0) }
            }
            .background(Color.black)
        }
    }

    private let heights = Heights()
    private let logo = Logo(url: URL(fileURLWithPath: "/"))
    private let path = UUID().uuidString

    private func address(tag: String? = nil) throws -> URL {
        try XCTUnwrap(URL(string: "https://example.invalid/\(path)" + (tag.map { "?tag=\($0)" } ?? "")))
    }

    private func show(title: String = "Movie") throws {
        logo.url = try address()
        try stage.show(Page(logo: logo, title: title, heights: heights), size: CGSize(width: 600, height: 700))
    }
}

/// The logo on the real pages: iPhone's, iPad's and tvOS's.
@MainActor
final class DetailLogoPageTests: XCTestCase {
    private var stage: LogoStage!
    private let path = UUID().uuidString
    private var savedServer: String?

    override func setUp() async throws {
        stage = LogoStage()
        savedServer = UserDefaults.standard.string(forKey: "serverURL")
        UserDefaults.standard.set("http://logo.stub", forKey: "serverURL")
        PageStubServer.reset()
        JellyfinClient.testURLProtocolClasses = [PageStubServer.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        await JellyfinClient.shared.configure(
            serverURL: try XCTUnwrap(URL(string: "http://logo.stub")), accessToken: "t", userId: "u1"
        )
    }

    override func tearDown() async throws {
        stage.close()
        PageStubServer.release()
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.clearCredentials()
        await JellyfinClient.shared.remakeSessionsForTesting()
        UserDefaults.standard.set(savedServer, forKey: "serverURL")
    }

    #if os(tvOS)
    func testTheFullItemsLogoTagKeepsTheTitleOnTVOS() async throws {
        try await assertTheFullItemKeepsTheTitle(asksWithTag: true)
    }

    func testAnItemWithoutALogoStopsTheWaitOnTVOS() async throws {
        try await assertAnItemWithoutALogoStopsTheWait()
    }

    func testALogoThatIsBackShowsOnTheNextVisitOnTVOS() async throws {
        try await assertALogoThatIsBackShowsOnTheNextVisit(asksWithTag: true)
    }

    func testAnOpenPageDoesNotKeepAskingForALogoThatIsNotFoundOnTVOS() async throws {
        try await assertAnOpenPageDoesNotKeepAsking()
    }

    private func page(_ item: BaseItemDto) -> some View { MediaDetailView(item: item) }
    private let size = CGSize(width: 1920, height: 1080)
    #else
    func testTheFullItemKeepsTheTitleOnIPhone() async throws {
        idiom = .phone
        try await assertTheFullItemKeepsTheTitle(asksWithTag: false)
    }

    func testAnItemWithoutALogoStopsTheWaitOnIPhone() async throws {
        idiom = .phone
        try await assertAnItemWithoutALogoStopsTheWait()
    }

    func testAnItemWithoutALogoStopsTheWaitOnIPad() async throws {
        idiom = .pad
        try await assertAnItemWithoutALogoStopsTheWait()
    }

    func testALogoThatIsBackShowsOnTheNextVisitOnIPhone() async throws {
        idiom = .phone
        try await assertALogoThatIsBackShowsOnTheNextVisit(asksWithTag: false)
    }

    func testALogoThatIsBackShowsOnTheNextVisitOnIPad() async throws {
        idiom = .pad
        try await assertALogoThatIsBackShowsOnTheNextVisit(asksWithTag: false)
    }

    func testAnOpenPageDoesNotKeepAskingForALogoThatIsNotFoundOnIPhone() async throws {
        idiom = .phone
        try await assertAnOpenPageDoesNotKeepAsking()
    }

    func testAnOpenPageDoesNotKeepAskingForALogoThatIsNotFoundOnIPad() async throws {
        idiom = .pad
        try await assertAnOpenPageDoesNotKeepAsking()
    }

    private var idiom = UIUserInterfaceIdiom.phone
    private func page(_ item: BaseItemDto) -> some View {
        NavigationStack { AdaptiveDetailView(item: item, deviceIdiom: idiom) }
    }
    private var size: CGSize { idiom == .phone ? CGSize(width: 400, height: 850) : CGSize(width: 1000, height: 1200) }
    #endif

    /// An episode as a Home row has it, without word of its show's logo: rows
    /// don't ask for it. The show's name is red squares, to be found on screen
    /// whatever colour the page gives its text.
    private func json(_ more: String) -> String {
        #"{"Id":"\#(path)","Name":"Two","Type":"Episode","SeriesId":"show-\#(path)","SeriesName":"🟥🟥🟥🟥","#
            + #""ParentBackdropItemId":"show-\#(path)","ParentBackdropImageTags":["b"]\#(more)}"#
    }

    private func open() throws {
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(json("").utf8))
        try stage.show(page(item), size: size)
    }

    private func assertTheFullItemKeepsTheTitle(asksWithTag: Bool, line: UInt = #line) async throws {
        // With a new position, or the item equals the row's (`==` is the id and
        // the watch state) and the tvOS page isn't drawn again for it.
        PageStubServer.hold(json(#","UserData":{"PlaybackPositionTicks":5},"ImageTags":{},"ParentLogoItemId":"show-\#(path)","ParentLogoImageTag":"logotag""#), for: path)
        try open()
        try await waitUntil("the logo is asked for") { self.stage.loader.isAsked }
        XCTAssertFalse(stage.showsTitle, line: line)
        try await waitUntil("the title shows") { self.stage.showsTitle }

        PageStubServer.release()
        if asksWithTag {
            try await waitUntil("the tagged logo is asked for") {
                self.stage.loader.asked.contains { $0.contains("tag=logotag") }
            }
        }
        for _ in 0..<10 {
            XCTAssertTrue(stage.showsTitle, line: line)
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// A 404 from a proxy while the server restarts: its item says there is a
    /// logo, so the 404 isn't believed for the rest of the session.
    private func assertALogoThatIsBackShowsOnTheNextVisit(asksWithTag: Bool) async throws {
        let asked = { self.stage.loader.asked.filter { !asksWithTag || $0.contains("tag=logotag") }.count }
        PageStubServer.hold(json(#","UserData":{"PlaybackPositionTicks":5},"ImageTags":{},"ParentLogoItemId":"show-\#(path)","ParentLogoImageTag":"logotag""#), for: path)
        PageStubServer.release()
        try open()
        try await waitUntil("the logo is asked for") { asked() > 0 }
        stage.loader.fail(status: 404)
        try await waitUntil("the title shows") { self.stage.showsTitle }
        try await Task.sleep(for: .milliseconds(500))

        let before = asked()
        try open()
        try await waitUntil("the logo is asked for again") { asked() > before }
        stage.loader.finish(with: try XCTUnwrap(LogoStage.logoData))
        try await waitUntil("the logo shows") { self.stage.showsLogo }
    }

    /// The item reports a logo and the server answers 404 every time: asked for
    /// once with the row's item and once with the full one, at most.
    private func assertAnOpenPageDoesNotKeepAsking() async throws {
        PageStubServer.hold(json(#","UserData":{"PlaybackPositionTicks":5},"ImageTags":{},"ParentLogoItemId":"show-\#(path)","ParentLogoImageTag":"logotag""#), for: path)
        PageStubServer.release()
        try open()
        try await waitUntil("the logo is asked for") { self.stage.loader.isAsked }
        for _ in 0..<50 {
            stage.loader.fail(status: 404)
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertLessThanOrEqual(stage.loader.asked.count, 2)
        XCTAssertTrue(stage.showsTitle)
    }

    /// "No logo" is read from the item's tags, so they have to be asked for.
    func testTheFullItemIsAskedForItsLogoTag() async throws {
        PageStubServer.hold(json(""), for: path)
        PageStubServer.release()
        _ = try await JellyfinClient.shared.getItem(itemId: path)
        let types = PageStubServer.itemQuery.first { $0.name == "EnableImageTypes" }?.value ?? ""
        XCTAssertTrue(types.split(separator: ",").contains("Logo"), types)
    }

    private func assertAnItemWithoutALogoStopsTheWait(line: UInt = #line) async throws {
        PageStubServer.hold(json(#","ImageTags":{}"#), for: path)
        try open()
        try await waitUntil("the logo is asked for") { self.stage.loader.isAsked }

        PageStubServer.release()
        try await waitUntil("the title shows") { self.stage.showsTitle }
        try await waitUntil("the request is dropped") { self.stage.loader.isCancelled }
    }
}

// MARK: - Support

@MainActor
func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
    for _ in 0..<100 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(100))
    }
    XCTFail("10 seconds passed before \(what)")
}

/// A window whose logos come from `loader`, read back by colour: the title is
/// red, the logo blue.
@MainActor
final class LogoStage {
    let loader = HeldLoader()
    private(set) var window: UIWindow?
    private let savedPipeline = ImagePipeline.shared

    init() {
        let loader = loader
        ImagePipeline.shared = ImagePipeline {
            $0.dataLoader = loader
            $0.imageCache = nil
        }
    }

    func close() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        ImagePipeline.shared = savedPipeline
    }

    static let logoData: Data? = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 200, height: 100), format: format).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        }
    }()

    func show(_ page: some View, size: CGSize) throws {
        window?.isHidden = true
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(rootView: page)
        window.isHidden = false
        self.window = window
    }

    var showsTitle: Bool { colors().title }
    var showsLogo: Bool { colors().logo }

    /// What is on screen, as RGBA rows.
    func screen() -> (width: Int, height: Int, pixels: [UInt8])? {
        guard let window else { return nil }
        let width = Int(window.bounds.width), height = Int(window.bounds.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let shot = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let image = shot.cgImage, let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (width, height, pixels)
    }

    private func colors() -> (title: Bool, logo: Bool) {
        guard let (width, height, pixels) = screen() else { return (false, false) }
        // Every other pixel of a TV's screen: enough, and quick in a debug build.
        let step = width > 1000 ? 2 : 1
        var red = 0, blue = 0
        for y in stride(from: 0, to: height, by: step) {
            for x in stride(from: 0, to: width, by: step) {
                let start = (y * width + x) * 4
                let (r, g, b) = (pixels[start], pixels[start + 1], pixels[start + 2])
                if r > 180, g < 110, b < 110 { red += 1 }
                if b > 180, r < 90, g < 90 { blue += 1 }
            }
        }
        return (red > 50, blue > 50)
    }
}

/// Answers a request only when told to, like a server that is slow or away.
final class HeldLoader: DataLoading, @unchecked Sendable {
    private struct Request {
        let url: URL?
        let didReceiveData: (Data, URLResponse) -> Void
        let completion: (Error?) -> Void
    }

    private final class Handle: Cancellable, @unchecked Sendable {
        let onCancel: () -> Void
        init(onCancel: @escaping () -> Void) { self.onCancel = onCancel }
        func cancel() { onCancel() }
    }

    private let lock = NSLock()
    private var held: [Request] = []
    private var addresses: [String] = []
    private var cancelled = false

    /// The logos asked for; the page's other pictures don't count.
    var asked: [String] { lock.withLock { addresses } }
    var isAsked: Bool { !asked.isEmpty }
    var isCancelled: Bool { lock.withLock { cancelled } }

    func loadData(
        with request: URLRequest,
        didReceiveData: @escaping (Data, URLResponse) -> Void,
        completion: @escaping (Error?) -> Void
    ) -> any Cancellable {
        let address = request.url?.absoluteString ?? ""
        guard address.contains("example.invalid") || address.contains("/Images/Logo") else {
            return Handle {}
        }
        lock.withLock {
            addresses.append(address)
            held.append(Request(url: request.url, didReceiveData: didReceiveData, completion: completion))
        }
        return Handle { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.cancelled = true }
        }
    }

    func finish(with data: Data) {
        for request in take() {
            guard let url = request.url else { continue }
            request.didReceiveData(data, URLResponse(
                url: url, mimeType: "image/png", expectedContentLength: data.count, textEncodingName: nil
            ))
            request.completion(nil)
        }
    }

    func fail(status: Int) {
        for request in take() { request.completion(DataLoader.Error.statusCodeUnacceptable(status)) }
    }

    private func take() -> [Request] {
        lock.withLock {
            defer { held = [] }
            return held
        }
    }
}

/// Holds the answer for one item until released. Lists are empty rather than
/// missing: a failed one puts up a toast, whose red icon would pass for a title.
final class PageStubServer: URLProtocol {
    nonisolated(unsafe) private static var itemPath = ""
    nonisolated(unsafe) private static var body = ""
    nonisolated(unsafe) private static var isReleased = false
    nonisolated(unsafe) private static var waiting: [PageStubServer] = []
    nonisolated(unsafe) private static var query: [URLQueryItem] = []
    private static let lock = NSLock()

    /// What the last request for the item asked for.
    static var itemQuery: [URLQueryItem] { lock.withLock { query } }

    static func reset() {
        lock.withLock {
            query = []
            itemPath = ""
            isReleased = false
            waiting = []
        }
    }

    static func hold(_ json: String, for itemID: String) {
        lock.withLock {
            itemPath = "/Users/u1/Items/\(itemID)"
            body = json
        }
    }

    static func release() {
        let held = lock.withLock {
            defer { waiting = [] }
            isReleased = true
            return waiting
        }
        for request in held { request.answer(200, lock.withLock { body }) }
    }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "logo.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let isItem = Self.lock.withLock { request.url?.path == Self.itemPath }
        guard isItem else {
            let isList = request.url?.path.hasPrefix("/Shows/") == true
            return isList ? answer(200, #"{"Items":[],"TotalRecordCount":0}"#) : answer(404, "")
        }
        let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        let isHeld = Self.lock.withLock {
            Self.query = query
            if !Self.isReleased { Self.waiting.append(self) }
            return !Self.isReleased
        }
        if !isHeld { answer(200, Self.lock.withLock { Self.body }) }
    }

    override func stopLoading() {}

    private func answer(_ status: Int, _ text: String) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
