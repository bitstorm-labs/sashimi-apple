import UIKit
import XCTest
@testable import Sashimi

/// Posters for the story: only for matched titles, through Jellyfin's Primary
/// image, and the poster's average colour for the poster card.
@MainActor
final class WrappedPosterLoaderTests: XCTestCase {
    /// Records every URL the loader asks for.
    private actor FetchLog {
        private(set) var urls: [URL] = []
        func record(_ url: URL) { urls.append(url) }
    }

    private func client() throws -> JellyfinClient {
        JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "token", userId: "me")
    }

    private func solid(red: Double, green: Double, blue: Double) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: CGSize(width: 40, height: 60), format: format).image { context in
            UIColor(red: red, green: green, blue: blue, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
        }
    }

    private func loader(_ log: FetchLog, image: UIImage? = nil) throws -> WrappedPosterLoader {
        WrappedPosterLoader(client: try client()) { url in
            await log.record(url)
            return image
        }
    }

    private func decode(_ json: String) throws -> Wrapped {
        try JSONDecoder().decode(Wrapped.self, from: Data(json.utf8))
    }

    func testNoPosterRequestForAnUnmatchedTitle() async throws {
        let log = FetchLog()
        let loader = try loader(log, image: solid(red: 1, green: 0, blue: 0))
        let nilURL = await loader.posterURL(for: nil)
        let emptyURL = await loader.posterURL(for: "")
        XCTAssertNil(nilURL)
        XCTAssertNil(emptyURL)
        let nilPoster = await loader.poster(for: nil)
        let emptyPoster = await loader.poster(for: "")
        XCTAssertNil(nilPoster)
        XCTAssertNil(emptyPoster)
        let urls = await log.urls
        XCTAssertEqual(urls, [])
    }

    func testPosterURLUsesThePrimaryImage() async throws {
        let found = try await loader(FetchLog()).posterURL(for: "s1")
        let url = try XCTUnwrap(found)
        XCTAssertEqual(url.path, "/Items/s1/Images/Primary")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "maxWidth", value: "600")])
    }

    func testPosterFetchesTheMatchedTitle() async throws {
        let log = FetchLog()
        let poster = try await loader(log, image: solid(red: 0, green: 1, blue: 0)).poster(for: "s1")
        XCTAssertNotNil(poster)
        let urls = await log.urls
        XCTAssertEqual(urls.map(\.path), ["/Items/s1/Images/Primary"])
    }

    func testAverageColourOfASolidPoster() throws {
        let average = try XCTUnwrap(WrappedPosterLoader.averageColour(of: solid(red: 0.8, green: 0.2, blue: 0.1)))
        XCTAssertEqual(average.red, 0.8, accuracy: 0.02)
        XCTAssertEqual(average.green, 0.2, accuracy: 0.02)
        XCTAssertEqual(average.blue, 0.1, accuracy: 0.02)
    }

    func testPostersSkipUnmatchedTitlesAndRepeats() async throws {
        let log = FetchLog()
        let wrapped = try decode(WrappedFixtures.fullJSON)
        let posters = try await loader(log, image: solid(red: 0, green: 0, blue: 1)).posters(for: wrapped)
        XCTAssertEqual(Set(posters.keys), ["s1", "s2", "s4", "s5"])
        let paths = await log.urls.map(\.path)
        XCTAssertEqual(paths.sorted(), ["s1", "s2", "s4", "s5"].map { "/Items/\($0)/Images/Primary" })
        XCTAssertFalse(paths.contains { $0.contains("null") })
    }

    func testUnmatchedPosterCardFallsBackToNavy() async throws {
        let log = FetchLog()
        let json = WrappedFixtures.fullJSON.replacingOccurrences(
            of: #""showOfYear":{"id":"s1""#, with: #""showOfYear":{"id":null"#)
        let wrapped = try decode(json)
        let colours = try await loader(log, image: solid(red: 1, green: 1, blue: 0)).posterColours(for: wrapped)
        XCTAssertNil(colours)
        XCTAssertEqual(WrappedThemeColors.theme(for: .showOfYear, wrapped: wrapped, poster: colours), .navy)
        let urls = await log.urls
        XCTAssertEqual(urls, [])
    }

    func testMatchedPosterCardTakesThePosterColour() async throws {
        let wrapped = try decode(WrappedFixtures.fullJSON)
        let found = try await loader(FetchLog(), image: solid(red: 0.8, green: 0.2, blue: 0.1)).posterColours(for: wrapped)
        let colours = try XCTUnwrap(found)
        // A red-orange poster: a warm hue, not the navy fallback.
        XCTAssertEqual(colours.background.hue, WrappedHSB.fromRGB(red: 0.8, green: 0.2, blue: 0.1).hue, accuracy: 0.02)
        XCTAssertEqual(WrappedThemeColors.theme(for: .showOfYear, wrapped: wrapped, poster: colours), colours)
        XCTAssertNotEqual(colours, .navy)
    }
}
