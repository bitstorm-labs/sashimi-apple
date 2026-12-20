import TVServices
import Foundation

class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> TVTopShelfContent? {
        let items = loadContinueWatchingItems()
        guard !items.isEmpty else { return nil }

        let topShelfItems = items.compactMap { item -> TVTopShelfSectionedItem? in
            guard let imageURL = URL(string: item.imageURL) else { return nil }

            let sectionedItem = TVTopShelfSectionedItem(identifier: item.id)
            sectionedItem.title = item.name
            sectionedItem.imageShape = .hdtv  // 16:9 widescreen aspect ratio

            sectionedItem.setImageURL(imageURL, for: .screenScale1x)
            sectionedItem.setImageURL(imageURL, for: .screenScale2x)

            // HomeViewModel writes BaseItemDto.progressPercent, which is already
            // a 0.0–1.0 fraction — the same range playbackProgress expects, so
            // no conversion is needed.
            if item.progress > 0 {
                sectionedItem.playbackProgress = item.progress
            }

            if let playURL = item.playURL {
                sectionedItem.playAction = TVTopShelfAction(url: playURL)
            }
            if let displayURL = item.displayURL {
                sectionedItem.displayAction = TVTopShelfAction(url: displayURL)
            }

            return sectionedItem
        }

        guard !topShelfItems.isEmpty else { return nil }

        let section = TVTopShelfItemCollection(items: topShelfItems)
        section.title = "Continue Watching"

        return TVTopShelfSectionedContent(sections: [section])
    }

    private func loadContinueWatchingItems() -> [TopShelfItem] {
        guard let defaults = UserDefaults(suiteName: TopShelfItem.appGroupIdentifier) else {
            return []
        }
        return TopShelfItem.load(from: defaults)
    }
}
