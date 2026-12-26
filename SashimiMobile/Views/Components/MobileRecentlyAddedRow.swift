import SwiftUI
import NukeUI

struct MobileRecentlyAddedRow<Destination: View>: View {
    let libraryId: String
    let libraryName: String
    let collectionType: String?
    let cardWidth: CGFloat
    let destination: (BaseItemDto) -> Destination

    init(
        libraryId: String,
        libraryName: String,
        collectionType: String?,
        cardWidth: CGFloat = MobileSizing.posterWidth,
        @ViewBuilder destination: @escaping (BaseItemDto) -> Destination
    ) {
        self.libraryId = libraryId
        self.libraryName = libraryName
        self.collectionType = collectionType
        self.cardWidth = cardWidth
        self.destination = destination
    }

    @State private var items: [BaseItemDto] = []
    @State private var episodeCounts: [String: Int] = [:]  // seriesId -> unplayed count
    @State private var isLoading = true

    private var isYouTubeLibrary: Bool {
        libraryName.lowercased().contains("youtube")
    }

    private var title: String {
        String(localized: "Recently Added \(libraryName)").cleanedYouTubeTitle
    }

    private var isTVLibrary: Bool {
        collectionType?.lowercased() == "tvshows"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MobileSpacing.sm) {
            // Section header
            HStack {
                Text(title)
                    .font(MobileTypography.headline)
                    .foregroundStyle(MobileColors.textPrimary)
                    .accessibilityAddTraits(.isHeader)

                Spacer()

                if items.count > 6 {
                    NavigationLink {
                        MobileRecentlyAddedGridView(
                            title: String(localized: "Recently Added \(libraryName)"),
                            items: items,
                            libraryName: libraryName,
                            episodeCounts: episodeCounts,
                            destination: destination
                        )
                    } label: {
                        Text("See All")
                            .font(MobileTypography.body)
                            .foregroundStyle(MobileColors.link)
                            .accessibilityLabel(SpokenText.seeAll(title))
                    }
                }
            }
            .padding(.horizontal, MobileSpacing.md)

            if isLoading && items.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .frame(height: 220)
            } else if items.isEmpty {
                Text("No items")
                    .font(MobileTypography.body)
                    .foregroundStyle(MobileColors.textTertiary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 100)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: MobileSpacing.sm) {
                        ForEach(items, id: \.id) { item in
                            NavigationLink {
                                destination(item)
                            } label: {
                                posterCard(for: item)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                ItemContextMenu(item: item)
                            }
                        }
                    }
                    .padding(.horizontal, MobileSpacing.md)
                }
            }
        }
        .task {
            await loadItems()
        }
    }

    private func posterCard(for item: BaseItemDto) -> some View {
        let key = item.seriesId ?? item.id
        let unplayedCount = episodeCounts[key]

        return MobileRecentlyAddedCard(
            item: item,
            width: cardWidth,
            libraryName: libraryName,
            isCircular: isYouTubeLibrary,
            isLandscape: false,
            badgeCount: (unplayedCount ?? 0) >= 1 ? unplayedCount : nil
        )
    }

    private func loadItems() async {
        do {
            let fetchLimit = 30

            let latestItems = try await SessionManager.shared.currentClient.getLatestMedia(
                parentId: libraryId,
                limit: fetchLimit,
                includeWatched: true,
                collectionType: collectionType
            )
            let dedupedItems = deduplicateBySeries(latestItems)
            items = dedupedItems

            // Fetch unplayed counts from series (for TV shows)
            if isTVLibrary {
                await loadUnplayedCounts(for: dedupedItems)
            }
        } catch {
            // Ignore errors
        }
        isLoading = false
    }

    private func loadUnplayedCounts(for items: [BaseItemDto]) async {
        let seriesIds = Set(items.compactMap { item -> String? in
            if item.type == .episode { return item.seriesId }
            if item.type == .video { return item.seriesId }
            if item.type == .series { return item.id }
            return nil
        })

        episodeCounts = await SeriesUnplayedCounts.load(
            seriesIds: Array(seriesIds), client: SessionManager.shared.currentClient
        )
    }

    private func deduplicateBySeries(_ items: [BaseItemDto]) -> [BaseItemDto] {
        var seen = Set<String>()
        var result: [BaseItemDto] = []

        for item in items {
            let key: String
            if item.type == .episode || item.type == .video {
                key = item.seriesId ?? item.id
            } else {
                key = item.id
            }
            if !seen.contains(key) {
                seen.insert(key)
                result.append(item)
            }
        }

        return Array(result.prefix(20))
    }
}

// MARK: - Recently Added Card (with badge support)

struct MobileRecentlyAddedCard: View {
    let item: BaseItemDto
    let width: CGFloat
    let libraryName: String?
    let isCircular: Bool
    let isLandscape: Bool
    let badgeCount: Int?
    /// Says "NEW", which the caller draws over the card.
    var isNew = false
    var serverURL: URL?
    var serverID: String?
    /// Artwork already on the device (offline Home); replaces the server image.
    var artwork: Image?

    @AppStorage("showQualityBadges") private var showQualityBadges = true
    @AppStorage("showReviewRatings") private var showReviewRatings = true
    @AppStorage("useEpisodeRatings") private var useEpisodeRatings = false
    @ObservedObject private var overrides = ItemStateOverrides.shared

    private var isYouTube: Bool {
        if let name = libraryName, name.lowercased().contains("youtube") {
            return true
        }
        return false
    }

    private var height: CGFloat {
        if isCircular {
            return width
        } else if isLandscape {
            return width * (9 / 16)
        } else {
            return width * (1 / PosterAspectRatio.portrait)
        }
    }

    // Title font grows with the cover so bigger grids (small iPhones now fill
    // 2 wide columns) get more readable labels; small covers stay at 13.
    /// The text-size multiplier (1 at the default size) for the title (#943).
    @ScaledMetric(relativeTo: .subheadline) private var textScale: CGFloat = 1
    private var titleFontSize: CGFloat { min(16, max(13, width * 0.095)) * textScale }

    private var imageURL: URL? {
        let imageId: String
        let imageType: String

        if isLandscape && item.type == .episode {
            // YouTube episodes: use episode's own thumbnail
            imageId = item.id
            imageType = "Primary"
        } else if item.type == .episode, let seriesId = item.seriesId {
            // Regular episodes: use series poster
            imageId = seriesId
            imageType = "Primary"
        } else {
            imageId = item.id
            imageType = "Primary"
        }

        return SessionManager.shared.screenClient(forServerID: serverID).syncImageURL(
            itemId: imageId,
            imageType: imageType,
            maxWidth: ImageSizing.pixelWidth(points: width),
            tag: item.imageTag(for: imageType, itemId: imageId),
            serverURL: serverURL
        )
    }

    private var imageRequest: ImageRequest? {
        guard let imageURL else { return nil }
        return SashimiImagePipeline.request(url: imageURL, serverID: serverID)
    }

    // Title only, no subtitle (matches tvOS)
    private var displayTitle: String {
        if isLandscape {
            // YouTube landscape: show video title
            return item.name
        }
        switch item.type {
        case .movie:
            return item.name
        case .series:
            return item.name.cleanedYouTubeTitle
        case .episode:
            return (item.seriesName ?? item.name).cleanedYouTubeTitle
        default:
            return item.name
        }
    }

    /// What VoiceOver says: the title, then what the card's badges show.
    private var accessibilityDescription: String {
        let showsBadges = !isCircular && !isLandscape
        return SpokenText.poster(
            item,
            title: displayTitle,
            isPlayed: overrides.isPlayed(item),
            newCount: badgeCount,
            isNew: isNew,
            quality: showQualityBadges && showsBadges ? item.qualityBadge : nil,
            rating: showReviewRatings && showsBadges ? item.coverReviewRating(useEpisodeRatings: useEpisodeRatings) : nil
        )
    }

    var body: some View {
        VStack(alignment: isCircular ? .center : .leading, spacing: MobileSpacing.xs) {
            ZStack(alignment: .topTrailing) {
                // Image
                posterImage
                    .frame(width: width, height: height)
                    .clipShape(isCircular ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: MobileCornerRadius.medium)))

                // Watched checkmark, following a mark made in this session
                if overrides.isPlayed(item) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(MobileTypography.scaled(20))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black, Color(red: 0.29, green: 0.73, blue: 0.47))
                        .padding(4)
                }

                // "X new" badge
                if let count = badgeCount, count >= 1 {
                    Text("\(count) new")
                        .font(MobileTypography.scaled(11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(BadgeColors.newCount)
                        .clipShape(Capsule())
                        .padding(4)
                }

                // Quality badge (bottom-right; top-right holds watched/new)
                if showQualityBadges, !isCircular, !isLandscape, let quality = item.qualityBadge {
                    QualityBadge(label: quality, fontSize: 11,
                                 horizontalPadding: 6, verticalPadding: 3, cornerRadius: 5)
                        .padding(4)
                        .frame(width: width, height: height, alignment: .bottomTrailing)
                }

                // Review rating badge (bottom-left; TMDb community rating)
                if showReviewRatings, !isCircular, !isLandscape,
                   let rating = item.coverReviewRating(useEpisodeRatings: useEpisodeRatings) {
                    ReviewRatingBadge(rating: rating, fontSize: 11, logoHeight: 11,
                                      horizontalPadding: 6, verticalPadding: 3, cornerRadius: 5)
                        .padding(4)
                        .frame(width: width, height: height, alignment: .bottomLeading)
                }
            }

            // Title (scales with cover size so larger grids read better)
            Text(displayTitle)
                .font(.system(size: titleFontSize, weight: .medium))
                .foregroundStyle(MobileColors.textPrimary)
                .lineLimit(1)
                .frame(width: width, height: titleFontSize + 5, alignment: isCircular ? .center : .leading)
        }
        .macHoverHighlight()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
    }

    private var posterImage: some View {
        Group {
            if let artwork {
                artwork
                    .resizable().scaledToFill()
            } else if imageRequest != nil {
                LazyImage(request: imageRequest) { state in
                    if let image = state.image {
                        image
                            .resizable().scaledToFill()
                    } else if state.error != nil {
                        placeholderImage
                    } else {
                        Rectangle()
                            .fill(MobileColors.cardBackground)
                    }
                }
            } else {
                placeholderImage
            }
        }
    }

    private var placeholderImage: some View {
        Rectangle()
            .fill(MobileColors.cardBackground)
            .overlay {
                Image(systemName: item.placeholderSymbol)
                    .accessibilityHidden(true)
                    .font(.title)
                    .foregroundStyle(MobileColors.textTertiary)
            }
    }
}

// MARK: - Grid View for "See All"

struct MobileRecentlyAddedGridView<Destination: View>: View {
    let title: String
    let items: [BaseItemDto]
    let libraryName: String
    let episodeCounts: [String: Int]
    let destination: (BaseItemDto) -> Destination

    private var isYouTubeLibrary: Bool {
        libraryName.lowercased().contains("youtube")
    }

    private var columns: [GridItem] {
        return [GridItem(.adaptive(minimum: MobileSizing.posterWidth), spacing: MobileSpacing.md)]
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: MobileSpacing.md) {
                ForEach(items, id: \.id) { item in
                    NavigationLink {
                        destination(item)
                    } label: {
                        gridCard(for: item)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        ItemContextMenu(item: item)
                    }
                }
            }
            .padding(MobileSpacing.md)
        }
        .navigationTitle(title.cleanedYouTubeTitle)
    }

    private func gridCard(for item: BaseItemDto) -> some View {
        let key = item.seriesId ?? item.id
        let unplayedCount = episodeCounts[key]

        return MobileRecentlyAddedCard(
            item: item,
            width: MobileSizing.posterWidth,
            libraryName: libraryName,
            isCircular: isYouTubeLibrary,
            isLandscape: false,
            badgeCount: (unplayedCount ?? 0) >= 1 ? unplayedCount : nil
        )
    }
}
