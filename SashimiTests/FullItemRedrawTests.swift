import SwiftUI
import XCTest
#if os(tvOS)
@testable import Sashimi
#else
@testable import SashimiMobile
#endif

/// A detail page opens on the item its row had and then loads the full one.
/// SwiftUI skips drawing for a value equal to the last, so the two have to
/// differ whenever anything on the page does (#1129).
@MainActor
final class FullItemRedrawTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    // MARK: Equality

    func testItemsDifferWhenTheirDetailsDo() throws {
        let row = try item("")
        for more in [
            #""Overview":"Plot""#, #""ImageTags":{"Primary":"new"}"#, #""ParentLogoImageTag":"t""#,
            #""People":[{"Id":"p","Name":"Ann"}]"#, #""CanDelete":true"#,
            #""Chapters":[{"StartPositionTicks":1}]"#, #""MediaStreams":[{"Type":"Video","Width":3840}]"#
        ] {
            let full = try item(",\(more)")
            XCTAssertNotEqual(row, full, more)
            XCTAssertEqual(full, try item(",\(more)"), more)
            XCTAssertEqual(row.hashValue, full.hashValue, "hashing stays on the id")
        }
    }

    // MARK: Drawing

    func testAPageAndItsPartsShowTheFullItem() async throws {
        let drawn = Drawn()
        try show(StatePage(item: try item(""), full: try item(#","Overview":"Plot""#), drawn: drawn))
        try await waitUntil("the page shows the plot") { drawn.page == "Plot" }
        try await waitUntil("its part shows the plot") { drawn.part == "Plot" }
    }

    func testAPageWithAModelAndItsPartsShowTheFullItem() async throws {
        let drawn = Drawn()
        let model = PageModel(item: try item(""))
        try show(ModelPage(model: model, drawn: drawn))
        try await waitUntil("the page is drawn") { drawn.page == "none" && drawn.part == "none" }
        model.item = try item(#","Overview":"Plot""#)
        try await waitUntil("the page shows the plot") { drawn.page == "Plot" }
        try await waitUntil("its part shows the plot") { drawn.part == "Plot" }
    }

    #if os(tvOS)
    /// The real page. The plot is green squares, to be found on screen.
    func testTheMoviePageShowsThePlotTheRowDidNotHave() async throws {
        let savedServer = UserDefaults.standard.string(forKey: "serverURL")
        UserDefaults.standard.set("http://full-item.stub", forKey: "serverURL")
        JellyfinClient.testURLProtocolClasses = [FullItemServer.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        await JellyfinClient.shared.configure(
            serverURL: try XCTUnwrap(URL(string: "http://full-item.stub")), accessToken: "t", userId: "u1"
        )

        try show(MediaDetailView(item: try item("")))
        try await waitUntil("the plot shows") { self.showsGreen }

        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.clearCredentials()
        await JellyfinClient.shared.remakeSessionsForTesting()
        UserDefaults.standard.set(savedServer, forKey: "serverURL")
    }
    #endif

    // MARK: Support

    private func item(_ more: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"m1","Name":"One","Type":"Movie"\#(more)}"#.utf8))
    }

    private func show(_ page: some View) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: page)
        window.isHidden = false
        self.window = window
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<50 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("5 seconds passed before \(what)")
    }

    #if os(tvOS)
    private var showsGreen: Bool {
        guard let window else { return false }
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
        ) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var green = 0
        for start in stride(from: 0, to: pixels.count, by: 8)
        where Int(pixels[start + 1]) > Int(max(pixels[start], pixels[start + 2])) + 40 {
            green += 1
        }
        return green > 200
    }
    #endif
}

/// What was last drawn.
private final class Drawn {
    var page: String?
    var part: String?
}

private struct Part: View {
    let item: BaseItemDto
    let drawn: Drawn

    var body: some View {
        drawn.part = item.overview ?? "none"
        return Text(item.overview ?? "none")
    }
}

/// Loads like the tvOS pages: the item is `@State`, and another value changes
/// with it.
private struct StatePage: View {
    @State var item: BaseItemDto
    let full: BaseItemDto
    let drawn: Drawn
    @State var isLoaded = false

    var body: some View {
        drawn.page = item.overview ?? "none"
        return VStack {
            Text(item.overview ?? "none")
            Part(item: item, drawn: drawn)
        }
        .opacity(isLoaded ? 1 : 0.9)
        .task {
            try? await Task.sleep(for: .milliseconds(200))
            item = full
            isLoaded = true
        }
    }
}

@MainActor
private final class PageModel: ObservableObject {
    @Published var item: BaseItemDto
    init(item: BaseItemDto) { self.item = item }
}

/// Loads like the iPhone and iPad pages, from a model.
private struct ModelPage: View {
    @ObservedObject var model: PageModel
    let drawn: Drawn

    var body: some View {
        drawn.page = model.item.overview ?? "none"
        return VStack {
            Text(model.item.overview ?? "none")
            Part(item: model.item, drawn: drawn)
        }
    }
}

#if os(tvOS)
/// The full item, and nothing else.
private final class FullItemServer: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "full-item.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let isItem = url.path == "/Users/u1/Items/m1"
        let squares = String(repeating: "🟩", count: 20)
        let body = isItem ? #"{"Id":"m1","Name":"One","Type":"Movie","Overview":"\#(squares)"}"# : ""
        guard let response = HTTPURLResponse(
            url: url, statusCode: isItem ? 200 : 404, httpVersion: "HTTP/1.1", headerFields: nil
        ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
#endif
