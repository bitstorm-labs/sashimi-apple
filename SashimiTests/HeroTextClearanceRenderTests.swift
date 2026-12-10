import SwiftUI
import UIKit
import XCTest
@testable import Sashimi

/// While the tvOS Wrapped banner sits over the hero's bottom band, the hero's
/// text must stay above it, whatever the slide: a live-channel slide (eyebrow,
/// two-line title, episode line, long overview) is the tallest. Too tall for
/// the space, the text drops its lower lines; it never grows the hero.
@MainActor
final class HeroTextClearanceRenderTests: XCTestCase {
    private let width: CGFloat = 1800
    private var heroHeight: CGFloat { width * 9 / 32 }

    func testATallChannelSlideStaysAboveTheBanner() async throws {
        try await assertTextClearsBanner(slide: HeroSlide(item: Self.episode, channel: Self.stamp), name: "channel")
    }

    func testAYouTubeSlideStaysAboveTheBanner() async throws {
        try await assertTextClearsBanner(slide: .library(Self.youtube), name: "youtube", libraryName: "YouTube")
    }

    private func assertTextClearsBanner(slide: HeroSlide, name: String, libraryName: String? = nil) async throws {
        let reveal = HomeHeroReveal(heroHeight: heroHeight, bannerHeight: Self.bannerHeight)
        let image = try await render(slide: slide, clearance: reveal.heroTextClearance, libraryName: libraryName, name: name)
        // Nothing bright from the text below the line 24 pt above the banner
        // (a few points' grace for text shadows), across the text column.
        let limit = reveal.bannerTop - HomeHeroReveal.textGap + 6
        let lowest = try lowestBrightRow(in: image, maxX: width * 0.6)
        XCTAssertLessThanOrEqual(lowest ?? 0, limit, "text reaches \(lowest ?? 0), limit \(limit)")
    }

    // MARK: - Hosting

    /// Laid out as HomeView lays it out: `clearance` 0 is no banner.
    private func hero(_ slide: HeroSlide, clearance: CGFloat, libraryName: String?) -> some View {
        let layout = HomeHeroReveal(heroHeight: heroHeight, bannerHeight: clearance > 0 ? Self.bannerHeight : nil).heroLayout
        return HeroSection(
            slides: [slide],
            libraryNames: libraryName.map { [slide.item.id: $0] } ?? [:],
            currentIndex: .constant(0),
            layout: layout,
            localBackdrop: { _ in nil }
        )
        .frame(width: width)
    }

    private func render(slide: HeroSlide, clearance: CGFloat, libraryName: String?, name: String) async throws -> UIImage {
        let host = UIHostingController(
            rootView: hero(slide, clearance: clearance, libraryName: libraryName)
                .frame(height: heroHeight, alignment: .top)
                .background(Color.black)
        )
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: heroHeight)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        func snapshot() -> UIImage {
            UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
        }
        // Settled once two snapshots taken 100 ms apart are identical (the
        // first needs the text drawn at all), or fail at 5 s.
        var image = snapshot()
        var stable = 0
        let deadline = Date().addingTimeInterval(5)
        while stable < 2, Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
            let next = snapshot()
            stable = next.pngData() == image.pngData() ? stable + 1 : 0
            image = next
        }
        XCTAssertEqual(stable, 2, "the hero never finished rendering")
        if let dir = ProcessInfo.processInfo.environment["HERO_SNAPSHOT_DIR"], let png = image.pngData() {
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("hero-\(name).png"))
        }
        return image
    }

    /// The lowest pixel row (in points, scale 1) with near-white text left of `maxX`.
    private func lowestBrightRow(in image: UIImage, maxX: CGFloat) throws -> CGFloat? {
        let cgImage = try XCTUnwrap(image.cgImage)
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let columns = min(width, Int(maxX))
        for row in stride(from: height - 1, through: 0, by: -1) {
            for column in 0..<columns {
                let index = (row * width + column) * 4
                if pixels[index] > 150, pixels[index + 1] > 150, pixels[index + 2] > 150 { return CGFloat(row) }
            }
        }
        return nil
    }

    // MARK: - Fixtures

    /// The banner as drawn on Apple TV.
    private static let bannerHeight: CGFloat = 110

    private static let stamp = HeroSlide.Stamp(id: "ch1", name: "Unscripted", endsAt: Date().addingTimeInterval(1800), logo: nil)

    private static let longOverview = String(repeating: "A long description of the programme that runs on and on. ", count: 8)

    private static let episode = item(
        id: "ep", name: "A Very Long Episode Title That Will Not Fit On One Line", type: .episode,
        seriesName: "An Unreasonably Long Series Name That Wraps Onto Two Lines On The Hero")

    private static let youtube = item(
        id: "yt", name: "The Thing I Love Most About Large Format Photography And Why I Keep Going Back To It",
        type: .episode, seriesName: "Kyle McDougall")

    private static func item(id: String, name: String, type: ItemType, seriesName: String?) -> BaseItemDto {
        BaseItemDto(
            id: id, name: name, type: type,
            seriesName: seriesName, seriesId: "s-\(id)", seasonId: nil, parentId: nil,
            indexNumber: 4, parentIndexNumber: 2, overview: longOverview,
            runTimeTicks: 27_000_000_000, userData: nil, imageTags: nil,
            backdropImageTags: nil, parentBackdropImageTags: nil,
            primaryImageAspectRatio: nil, mediaType: nil, libraryName: nil, productionYear: 2024,
            communityRating: 8.1, officialRating: nil, genres: nil,
            taglines: nil, people: nil, criticRating: 91,
            premiereDate: nil, chapters: nil, path: nil, remoteTrailers: nil,
            localTrailerCount: nil, mediaStreams: nil
        )
    }
}
