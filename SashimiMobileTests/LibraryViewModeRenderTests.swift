import SwiftUI
import XCTest
@testable import SashimiMobile

/// #497: each library view mode renders its layout. Set SNAPSHOT_DIR to keep
/// the PNGs (artwork stays a placeholder: no server in a test).
@MainActor
final class LibraryViewModeRenderTests: XCTestCase {
    private func movies() throws -> [BaseItemDto] {
        let json = #"""
        [{"Id":"a","Name":"Arrival","Type":"Movie","ProductionYear":2016,"RunTimeTicks":69600000000,"CommunityRating":7.9,
          "Overview":"A linguist works with the military to communicate with alien lifeforms after twelve mysterious spacecraft appear.",
          "UserData":{"Played":true}},
         {"Id":"b","Name":"Blade Runner 2049","Type":"Movie","ProductionYear":2017,"RunTimeTicks":98400000000,"CommunityRating":8.0,
          "Overview":"A young blade runner's discovery of a long-buried secret leads him to track down a former blade runner."},
         {"Id":"c","Name":"Dune","Type":"Movie","ProductionYear":2021,"RunTimeTicks":93000000000,"CommunityRating":7.8,
          "Overview":"Paul Atreides leads nomadic tribes in a battle to control the desert planet Arrakis."}]
        """#
        return try JSONDecoder().decode([BaseItemDto].self, from: Data(json.utf8))
    }

    @ViewBuilder
    private func layout(_ mode: LibraryViewMode, items: [BaseItemDto]) -> some View {
        Group {
            if mode.isList {
                VStack(spacing: 0) {
                    ForEach(items, id: \.id) { item in
                        LibraryItemRow(item: item, mode: mode, titleColor: MobileColors.textPrimary,
                                       detailColor: MobileColors.textSecondary)
                            .padding(.vertical, mode == .list ? 8 : 12)
                        Divider().overlay(MobileColors.progressBackground)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(items, id: \.id) { item in
                        MobileRecentlyAddedCard(item: item, width: mode == .thumbnails ? 170 : 110, libraryName: nil,
                                                isCircular: false, isLandscape: mode == .thumbnails, badgeCount: nil,
                                                artwork: Image(systemName: "film"))
                    }
                }
            }
        }
        .padding(16)
        .frame(width: mode == .thumbnails ? 570 : 390, alignment: .leading)
        .background(MobileColors.background)
    }

    func testEveryModeRendersItsLayout() throws {
        let items = try movies()
        var heights: [LibraryViewMode: CGFloat] = [:]
        for mode in LibraryViewMode.allCases {
            let renderer = ImageRenderer(content: layout(mode, items: items))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage, mode.rawValue)
            heights[mode] = image.size.height
            let attachment = XCTAttachment(image: image)
            attachment.name = "library-\(mode.rawValue)"
            attachment.lifetime = .keepAlways
            add(attachment)
            if let dir = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"], let png = image.pngData() {
                try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("library-\(mode.rawValue).png"))
            }
        }
        // Info List rows carry plot and metadata, so they stand taller than List rows.
        XCTAssertGreaterThan(heights[.infoList] ?? 0, heights[.list] ?? 0)
    }
}
