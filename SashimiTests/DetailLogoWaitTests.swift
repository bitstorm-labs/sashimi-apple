import Nuke
import SwiftUI
import XCTest
#if os(tvOS)
@testable import Sashimi
#else
@testable import SashimiMobile
#endif

/// A logo that is slow, or never comes: the image session waits up to two
/// minutes for a server it can't reach. Runs in both apps.
@MainActor
final class DetailLogoWaitTests: XCTestCase {
    private var savedPipeline: ImagePipeline?
    private var window: UIWindow?
    private var height: CGFloat = 0
    private let loader = HeldLoader()

    override func setUp() async throws {
        savedPipeline = ImagePipeline.shared
        let loader = loader
        ImagePipeline.shared = ImagePipeline {
            $0.dataLoader = loader
            $0.imageCache = nil
        }
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        if let savedPipeline { ImagePipeline.shared = savedPipeline }
    }

    func testTheTitleShowsWhileTheLogoKeepsThePageWaiting() async throws {
        try show()
        try await waitUntil("the title shows") { self.colors().title }
    }

    func testALateLogoReplacesTheTitleWithoutMovingThePage() async throws {
        try show()
        try await waitUntil("the title shows") { self.colors().title }
        let before = height

        loader.finish(with: try XCTUnwrap(Self.logoData))
        try await waitUntil("the logo shows") { self.colors().logo }

        XCTAssertFalse(colors().title)
        XCTAssertEqual(height, before, accuracy: 0.5)
    }

    /// The common case: no title flashes up before a logo that is on time.
    func testALogoOnTimeShowsNoTitle() async throws {
        try show()
        try await waitUntil("the logo is asked for") { self.loader.isAsked }
        XCTAssertFalse(colors().title)

        loader.finish(with: try XCTUnwrap(Self.logoData))
        try await waitUntil("the logo shows") { self.colors().logo }
        XCTAssertFalse(colors().title)
    }

    // MARK: - Helpers

    /// A solid blue logo; the title is red, the page black.
    private static let logoData: Data? = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 200, height: 100), format: format).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        }
    }()

    private func show() throws {
        let url = try XCTUnwrap(URL(string: "https://example.invalid/logo-\(UUID().uuidString).png"))
        let logo = DetailLogo(
            url: url, serverID: nil, maxSize: CGSize(width: 300, height: 100),
            title: "Movie", font: .system(size: 40, weight: .bold), color: Color(red: 1, green: 0, blue: 0)
        )
        let page = ScrollView {
            logo.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { self.height = $0 }
        }
        .background(Color.black)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        window.rootViewController = UIHostingController(rootView: page)
        window.isHidden = false
        self.window = window
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("10 seconds passed before \(what)")
    }

    /// What is on screen, by colour.
    private func colors() -> (title: Bool, logo: Bool) {
        guard let window else { return (false, false) }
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
        ) else { return (false, false) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var red = 0, blue = 0
        for start in stride(from: 0, to: pixels.count, by: 4) {
            if pixels[start] > 180, pixels[start + 2] < 90 { red += 1 }
            if pixels[start + 2] > 180, pixels[start] < 90 { blue += 1 }
        }
        return (red > 50, blue > 50)
    }
}

/// Answers a request only when told to, like a server that is slow or away.
private final class HeldLoader: DataLoading, @unchecked Sendable {
    private struct Request {
        let url: URL?
        let didReceiveData: (Data, URLResponse) -> Void
        let completion: (Error?) -> Void
    }

    private struct Nothing: Cancellable {
        func cancel() {}
    }

    private let lock = NSLock()
    private var held: [Request] = []

    var isAsked: Bool { lock.withLock { !held.isEmpty } }

    func loadData(
        with request: URLRequest,
        didReceiveData: @escaping (Data, URLResponse) -> Void,
        completion: @escaping (Error?) -> Void
    ) -> any Cancellable {
        lock.withLock {
            held.append(Request(url: request.url, didReceiveData: didReceiveData, completion: completion))
        }
        return Nothing()
    }

    func finish(with data: Data) {
        let requests = lock.withLock {
            defer { held = [] }
            return held
        }
        for request in requests {
            guard let url = request.url else { continue }
            request.didReceiveData(data, URLResponse(
                url: url, mimeType: "image/png", expectedContentLength: data.count, textEncodingName: nil
            ))
            request.completion(nil)
        }
    }
}
