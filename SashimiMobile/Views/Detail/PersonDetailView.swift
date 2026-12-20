import SwiftUI
import NukeUI

struct PersonDetailView: View {
    let person: PersonInfo
    let excludingItemID: String?
    let excludingTitleKey: String?
    let originatingServerID: String?
    let onSelectSource: (ServerMediaResult) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel = PersonFilmographyViewModel()
    @State private var selectedGroup: ServerMediaResultGroup?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MobileSpacing.lg) {
                headerSection
                filmographySection
            }
            .padding(.horizontal, MobileSpacing.md)
            .padding(.vertical, MobileSpacing.md)
        }
        .background(MobileColors.background)
        .silencesHeroTrailer()
        .navigationTitle(person.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    dismiss()
                } label: {
                    Label("Back", systemImage: "chevron.left")
                }
                .accessibilityHint("Return to the previous screen")
            }
        }
        .sheet(item: $selectedGroup) { group in
            ServerMediaSourcePickerView(group: group) { source in
                selectedGroup = nil
                onSelectSource(source)
            }
            .dismissesOnOutsideTap()
        }
        .task {
            await loadFilmography()
        }
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: MobileSpacing.md) {
            personImage

            VStack(alignment: .leading, spacing: MobileSpacing.xs) {
                Text(person.name)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(MobileColors.textPrimary)

                Text(person.displayRole ?? String(localized: "Cast & Crew"))
                    .font(MobileTypography.body)
                    .foregroundStyle(MobileColors.textSecondary)
            }
        }
    }

    @ViewBuilder
    private var personImage: some View {
        if person.primaryImageTag != nil,
           let imageURL = SessionManager.shared.screenClient(forServerID: originatingServerID).personImageURL(
               personId: person.id,
               maxWidth: ImageSizing.pixelWidth(points: 96),
               tag: person.primaryImageTag,
               serverURL: personServerURL
           ) {
            LazyImage(request: SashimiImagePipeline.request(url: imageURL, serverID: originatingServerID)) { state in
                if let image = state.image {
                    image
                        .resizable().scaledToFill()
                } else {
                    personPlaceholder
                }
            }
            .frame(width: 96, height: 96)
            .clipShape(Circle())
        } else {
            personPlaceholder
        }
    }

    private var personServerURL: URL? {
        if let originatingServerID {
            return SessionManager.shared.servers.first(where: { $0.id == originatingServerID })?.url
        }
        return SessionManager.shared.serverURL
    }

    private var personPlaceholder: some View {
        Circle()
            .fill(MobileColors.cardBackground)
            .frame(width: 96, height: 96)
            .overlay {
                Image(systemName: "person.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(MobileColors.textTertiary)
            }
    }

    @ViewBuilder
    private var filmographySection: some View {
        VStack(alignment: .leading, spacing: MobileSpacing.sm) {
            Text("Filmography Across Servers")
                .font(MobileTypography.headline)
                .foregroundStyle(MobileColors.textPrimary)

            switch viewModel.state {
            case .idle, .loading:
                ProgressView("Loading filmography...")
                    .frame(maxWidth: .infinity, minHeight: 240)
            case .unavailable:
                ContentUnavailableView {
                    Label("Filmography Unavailable", systemImage: "wifi.slash")
                } description: {
                    Text("Connect to your Jellyfin server to view this person's other media.")
                } actions: {
                    Button("Retry") {
                        Task { await loadFilmography() }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 240)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn't Load Filmography", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") {
                        Task { await loadFilmography() }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 240)
            case .loaded:
                if viewModel.items.isEmpty {
                    ContentUnavailableView(
                        "No Other Movies or Shows",
                        systemImage: "film.stack",
                        description: Text("No other accessible media was found for this person.")
                    )
                    .frame(maxWidth: .infinity, minHeight: 240)
                } else {
                    LazyVStack(spacing: MobileSpacing.xs) {
                        ForEach(viewModel.items) { group in
                            Button {
                                select(group)
                            } label: {
                                PersonFilmographyRow(group: group)
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(group.primary.item.displayTitle)
                            .accessibilityHint(group.sources.count > 1 ? LocalizedStringKey("Choose a server to open title details") : LocalizedStringKey("Open title details"))
                        }
                    }
                }
            }
        }
    }

    private func loadFilmography() async {
        let serverID = originatingServerID ?? SessionManager.shared.activeServerId
        await viewModel.load(
            person: person,
            originatingServerID: serverID,
            excludingItemID: excludingItemID,
            excludingTitleKey: excludingTitleKey,
            isOffline: !NetworkMonitor.shared.isOnline
        )
    }

    private func select(_ group: ServerMediaResultGroup) {
        if group.sources.count == 1, let source = group.sources.first {
            onSelectSource(source)
        } else {
            selectedGroup = group
        }
    }
}

private struct PersonFilmographyRow: View {
    let group: ServerMediaResultGroup

    @AppStorage("showQualityBadges") private var showQualityBadges = true
    @AppStorage("showReviewRatings") private var showReviewRatings = true
    @AppStorage("useEpisodeRatings") private var useEpisodeRatings = false

    private var item: BaseItemDto { group.primary.item }

    var body: some View {
        HStack(spacing: MobileSpacing.sm) {
            VStack(alignment: .leading, spacing: MobileSpacing.xxs) {
                Text(item.displayTitle)
                    .font(MobileTypography.title)
                    .foregroundStyle(MobileColors.textPrimary)
                    .lineLimit(2)

                HStack(spacing: MobileSpacing.xs) {
                    if let year = item.displayYear {
                        metadataText(String(year))
                    }
                    if let type = item.type {
                        metadataText(Self.typeLabel(type))
                    }
                    if let officialRating = item.officialRating {
                        metadataText(officialRating)
                    }
                    if showReviewRatings,
                       let rating = item.coverReviewRating(useEpisodeRatings: useEpisodeRatings) {
                        ReviewRatingBadge(
                            rating: rating,
                            fontSize: 11,
                            logoHeight: 11,
                            horizontalPadding: 6,
                            verticalPadding: 3,
                            cornerRadius: 5
                        )
                    }
                    if showQualityBadges, let quality = item.qualityBadge {
                        QualityBadge(
                            label: quality,
                            fontSize: 11,
                            horizontalPadding: 6,
                            verticalPadding: 3,
                            cornerRadius: 5
                        )
                    }
                }

                ServerSourcePillsView(sources: group.sources)
            }

            Spacer(minLength: MobileSpacing.xs)

            HStack {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MobileColors.textTertiary)
            }
        }
        .padding(.horizontal, MobileSpacing.sm)
        .padding(.vertical, MobileSpacing.sm)
        .frame(maxWidth: .infinity, minHeight: MobileSizing.minTappableSize, alignment: .leading)
        .background(MobileColors.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: MobileCornerRadius.medium))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityDescription)
        .accessibilityHint("Open title details")
    }

    /// The type's name on screen; `rawValue` is the server's identifier, so it is
    /// only the fallback for types this row never shows.
    private static func typeLabel(_ type: ItemType) -> String {
        switch type {
        case .movie: return String(localized: "Movie")
        case .series: return String(localized: "Show")
        case .season: return String(localized: "Season")
        case .episode: return String(localized: "Episode")
        case .video: return String(localized: "Video")
        default: return type.displayName
        }
    }

    private func metadataText(_ value: String) -> some View {
        Text(value)
            .font(MobileTypography.caption)
            .foregroundStyle(MobileColors.textSecondary)
    }

    private var accessibilityDescription: String {
        var parts = [item.displayTitle]
        if let year = item.displayYear {
            parts.append(String(year))
        }
        if let rating = item.coverReviewRating(useEpisodeRatings: useEpisodeRatings) {
            parts.append(String(localized: "rating \(String(format: "%.1f", rating))"))
        }
        if let quality = item.qualityBadge {
            parts.append(quality)
        }
        return parts.joined(separator: ", ")
    }
}
