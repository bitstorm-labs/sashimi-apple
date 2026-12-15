import SwiftUI
import XCTest
@testable import SashimiMobile

/// #943: iPhone/iPad text follows the person's text size.
@MainActor
final class DynamicTypeTests: XCTestCase {
    func testEveryTypographySizeMapsToTheTextStyleOfThatSize() {
        let expected: [CGFloat: Font.TextStyle] = [
            11: .caption2, 12: .caption, 13: .footnote, 14: .subheadline, 15: .subheadline,
            16: .callout, 17: .body, 20: .title3, 22: .title2, 28: .title, 34: .largeTitle
        ]
        for (size, style) in expected {
            XCTAssertEqual(MobileTypography.textStyle(forSize: size), style, "\(size)pt")
        }
        XCTAssertNil(MobileTypography.textStyle(forSize: 18), "a size no style has stays fixed")
    }

    private func episode() throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(#"""
        {"Id":"e1","Name":"The One Where Everything Takes a Very Long Title","Type":"Episode",
         "SeriesName":"A Show With a Long Name","SeriesId":"s1","IndexNumber":4,"ParentIndexNumber":2,
         "RunTimeTicks":26400000000,"ProductionYear":2026,
         "UserData":{"PlaybackPositionTicks":9000000000,"PlayedPercentage":34,"Played":false}}
        """#.utf8))
    }

    private func cards(_ item: BaseItemDto) -> some View {
        HStack(alignment: .top, spacing: 16) {
            MobileContinueWatchingCard(item: item, width: 300, artwork: Image(systemName: "film"))
            MobileRecentlyAddedCard(item: item, width: 140, libraryName: nil, isCircular: false,
                                    isLandscape: false, badgeCount: 3, artwork: Image(systemName: "film"))
            VStack(alignment: .leading, spacing: 6) {
                Text("Display").font(MobileTypography.displayMedium)
                Text("Headline").font(MobileTypography.headline)
                Text("Title").font(MobileTypography.title)
                Text("Body text").font(MobileTypography.body)
                Text("Caption").font(MobileTypography.caption)
            }
            .foregroundStyle(.white)
        }
        .padding(16)
        .background(MobileColors.background)
    }

    private func render(_ item: BaseItemDto, at size: DynamicTypeSize) -> UIImage? {
        let renderer = ImageRenderer(content: cards(item).environment(\.dynamicTypeSize, size))
        renderer.scale = 2
        return renderer.uiImage
    }

    /// The cards grow with the text instead of clipping it in fixed-height
    /// frames. Set SNAPSHOT_DIR to keep the PNGs (before/after screenshots).
    func testCardsGrowWithTheTextSize() throws {
        let item = try episode()
        let regular = try XCTUnwrap(render(item, at: .large))
        let large = try XCTUnwrap(render(item, at: .accessibility1))
        XCTAssertGreaterThan(large.size.height, regular.size.height, "fixed-height frames would keep the cards the same height")

        for (name, image) in [("default", regular), ("accessibility1", large)] {
            let attachment = XCTAttachment(image: image)
            attachment.name = "cards-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
            if let dir = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"], let png = image.pngData() {
                try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("cards-\(name).png"))
            }
        }
    }
}
