import SwiftUI
import NukeUI

struct MediaDetailView: View {
    var forceYouTubeStyle: Bool = false
    let serverID: String?
    @Environment(\.dismiss) var dismiss
    @State var item: BaseItemDto
    /// Whether `item` is the server's full one, not a row's.
    @State var hasFullItem = false
    @State var showingPlayer = false
    @State var startFromBeginning = false

    @State var isWatched: Bool = false
    @State var hasProgress: Bool = false

    init(item: BaseItemDto, forceYouTubeStyle: Bool = false, serverID: String? = nil) {
        self.forceYouTubeStyle = forceYouTubeStyle
        self.serverID = serverID
        self._item = State(initialValue: item)
    }
    @State var seasons: [BaseItemDto] = []
    @State var episodes: [BaseItemDto] = []
    @State var selectedSeason: BaseItemDto?
    @State var selectedEpisode: BaseItemDto?
    @State var mediaInfo: MediaSourceInfo?
    @State var seriesOfficialRating: String?
    @State var seriesGenres: [String]?
    @State var seriesCommunityRating: Double?
    /// The show's airing status, for an episode's status pill.
    @State var seriesStatus: String?
    @State var seriesCriticRating: Int?
    /// What a series' Play button plays.
    @State var nextPlay: PlayChoice<BaseItemDto> = .finding
    @State var playPress = PlayPress()
    /// Goes up when Play is pressed after a failed look: loads again.
    @State var loadAttempt = 0
    /// The main row's button with the focus.
    @FocusState var rowFocus: DetailRowAction?
    @State var isLoadingEpisodes = false
    @State var showingSeriesDetail: BaseItemDto?
    /// The season page (#760): Go to Season, or a season tab pressed again.
    @State var showingSeasonDetail: BaseItemDto?
    @State var showingEpisodeDetail: BaseItemDto?
    @State var showingPersonDetail: PersonInfo?
    @State var pendingServerMedia: ServerMediaResult?
    @State var selectedServerMedia: ServerMediaResult?
    @State var showingFileInfo = false
    @State var showingDeleteConfirm = false
    @State var seasonWatchRequest: SeasonWatchRequest?
    @State var showingFullOverview = false
    @State var isFavorite: Bool = false
    /// A favorite mark is on its way; a second one waits for it.
    @State var isSendingFavorite = false
    @State var isRefreshing = false
    @State var refreshID = UUID()
    @FocusState var isMoreButtonFocused: Bool
    /// Add to Channel, for the active server's administrators.
    @State var channelTarget: ChannelTarget?
    /// Add to List (shared lists), on the active server's titles.
    @State var showingAddToList = false
    /// Set when Seerr says this show is missing seasons: the More menu then
    /// offers "Request Missing Seasons".
    @State var missingSeasonsTarget: SeerrTarget?
    @State var requestingSeasons: SeerrTarget?
    @ObservedObject var session = SessionManager.shared

    var isSeries: Bool { item.type == .series }
    var nextEpisodeToPlay: BaseItemDto? { nextPlay.target }
    var isEpisode: Bool { item.type == .episode }
    private var isVideo: Bool { item.type == .video }
    var isMovie: Bool { item.type == .movie }

    // YouTube-style content uses landscape thumbnails instead of portrait posters
    var isYouTubeStyle: Bool {
        // Explicitly set from calling context
        if forceYouTubeStyle { return true }
        // Videos are always YouTube-style
        if isVideo { return true }
        // Episodes with landscape primary image (aspect ratio > 1) are YouTube-style
        if isEpisode {
            if let aspectRatio = item.primaryImageAspectRatio, aspectRatio > 1.0 {
                return true
            }
            // Fallback: no parent backdrops or youtube in path
            if !seriesHasBackdrop || (item.path?.lowercased().contains("youtube") ?? false) {
                return true
            }
        }
        return false
    }

    // YouTube series (channels) should show circular art like in the library list
    var isYouTubeSeriesStyle: Bool {
        isSeries && forceYouTubeStyle
    }

    // Episode from YouTube library - show circular channel art instead of series logo
    var isYouTubeChannelEpisode: Bool {
        isEpisode && (forceYouTubeStyle || (item.path?.lowercased().contains("youtube") ?? false))
    }

    // Check if series has backdrop images available
    private var seriesHasBackdrop: Bool {
        // For episodes, check parent series backdrop tags
        if isEpisode {
            if let tags = item.parentBackdropImageTags, !tags.isEmpty {
                return true
            }
            return false
        }
        // For series/movies, check own backdrop tags
        if let tags = item.backdropImageTags, !tags.isEmpty {
            return true
        }
        return false
    }

    var body: some View {
        // A season has its own page (#760), wherever it's opened from: a
        // deep link, search, a row.
        if item.type == .season {
            SeasonDetailView(season: item, serverID: serverID, forceYouTubeStyle: forceYouTubeStyle)
        } else {
            itemBody
        }
    }

    private var itemBody: some View {
        ScrollView {
            VStack(spacing: 0) {
                Spacer().frame(height: isEpisode ? 0 : 20)
                mainContentSection
            }
        }
        .background {
            DetailHeroBackground(
                image: DetailHero.tvImage(for: item, isYouTubeSeries: isYouTubeSeriesStyle),
                isYouTubeSeries: isYouTubeSeriesStyle,
                tagSource: item,
                trailerItem: item,
                serverID: serverID,
                refreshID: refreshID
            )
        }
        .themeSong(for: item)
        // A full-screen cover: the app root's toasts draw under it (#875).
        .toastOverlay()
        .fullScreenCover(isPresented: $showingPlayer) {
            PlayerView(
                item: selectedEpisode ?? item,
                serverID: serverID,
                startFromBeginning: startFromBeginning
            )
        }
        .fullScreenCover(item: $showingSeriesDetail) { series in
            MediaDetailView(item: series, forceYouTubeStyle: forceYouTubeStyle, serverID: serverID)
        }
        .fullScreenCover(item: $showingSeasonDetail) { season in
            SeasonDetailView(season: season, serverID: serverID, forceYouTubeStyle: forceYouTubeStyle)
        }
        .fullScreenCover(item: $showingEpisodeDetail) { episode in
            MediaDetailView(item: episode, forceYouTubeStyle: forceYouTubeStyle, serverID: serverID)
        }
        .fullScreenCover(item: $showingPersonDetail, onDismiss: presentPendingServerMedia) { person in
            PersonDetailView(
                person: person,
                excludingItemID: item.id,
                excludingTitleKey: ServerMediaResultGrouping.titleKey(for: item),
                originatingServerID: serverID ?? SessionManager.shared.activeServerId,
                onSelectSource: queueServerMedia
            )
        }
        .fullScreenCover(item: $selectedServerMedia) { source in
            NavigationStack {
                ServerScopedMediaDetailView(source: source)
            }
        }
        .fullScreenCover(item: $channelTarget) { target in
            AddToChannelView(target: target)
        }
        .fullScreenCover(isPresented: $showingAddToList) {
            AddToListView(item: item)
        }
        .sheet(isPresented: $showingFullOverview) {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    Text(item.name)
                        .font(Typography.headlineSmall)
                        .foregroundStyle(SashimiTheme.textPrimary)
                    Text(item.overview ?? "")
                        .font(Typography.body)
                        .foregroundStyle(SashimiTheme.textSecondary)
                }
                .padding(Spacing.xl)
                .frame(maxWidth: 1100, alignment: .leading)
            }
            .background(SashimiTheme.background)
        }
        .alert("File Info", isPresented: $showingFileInfo) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(mediaInfo?.path ?? String(localized: "Path not available"))
        }
        .confirmationDialog("Delete Item", isPresented: $showingDeleteConfirm, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task { await deleteItem() }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Are you sure you want to delete this item? This cannot be undone.")
        }
        .seasonWatchConfirmation($seasonWatchRequest) { request in
            Task { await applySeasonWatch(request) }
        }
        .task(id: loadAttempt) {
            await loadContent()
            finishPlayPress(playPress.settle(nextPlay))
        }
        // Whoever has moved off Play is no longer waiting for it.
        .finishesPlayPress($playPress, when: nextPlay, hasMovedOn: rowFocus != .play, perform: finishPlayPress)
        .onChange(of: nextPlay) { _, choice in
            // Play goes once the focus is on the next button.
            if isSeries, !choice.offersPlay, rowFocus == .play { rowFocus = mainRowActions.first { $0 != .play } }
        }
        // Re-checked once the full item (with its TMDB id) has loaded.
        .task(id: "\(item.id)-\(item.tmdbId ?? 0)") {
            missingSeasonsTarget = await SeerrDetailModel.missingSeasonsTarget(for: item)
        }
        .fullScreenCover(item: $requestingSeasons) { target in
            SeerrDetailView(target: target, opensSeasonPicker: true)
        }
        .onAppear {
            isWatched = item.userData?.played ?? false
            hasProgress = item.progressPercent > 0
            isFavorite = item.userData?.isFavorite ?? false
        }
        .onChange(of: showingPlayer) { _, isShowing in
            if !isShowing {
                // Reset startFromBeginning and refresh item data when returning from player
                startFromBeginning = false
                // selectedEpisode is what the player actually played (a trailer,
                // a shuffled episode, or next-up). Leaving it set meant the NEXT
                // press of Play replayed that instead of the item: play a movie's
                // trailer, come back, press Play, and you got the trailer again
                // with no way out short of leaving the detail view.
                selectedEpisode = nil
                Task { await refreshItemState() }
            }
        }
        // The player now closes before its stopped report has reached the
        // server (#591), so the refresh above can read the position from
        // before this viewing. This one runs once the report is in.
        .onReceive(NotificationCenter.default.publisher(for: .playbackDidEnd)) { _ in
            Task { await refreshItemState() }
        }
        // A watched mark made anywhere (an episode's page, a row's long-press
        // menu, a season mark) shows on this page's episode cards (#750).
        .onReceive(NotificationCenter.default.publisher(for: .sashimiPlayedStateDidChange)) { note in
            guard let change = PlayedStateChange.from(note) else { return }
            Task { await applyPlayedStateChange(change) }
        }
    }

    // MARK: - Main Content

    /// The overview's width: the Spotlight's dark left side (#894), so the
    /// text never runs over the bright part of the backdrop.
    static let headerWidth: CGFloat = 1000

    private var mainContentSection: some View {
        VStack(alignment: .leading, spacing: 30) {
            // The Spotlight layout (#894): logo or title, details and overview
            // on the backdrop's dark side, no poster beside them.
            VStack(alignment: .leading, spacing: 20) {
                if isEpisode {
                    episodeHeaderSection
                } else if isSeries {
                    seriesHeaderSection
                } else {
                    infoSection
                }
                if let overview = item.overview {
                    Text(overview)
                        .font(.body)
                        .foregroundStyle(SashimiTheme.textPrimary.opacity(0.85))
                        .lineLimit(3)
                        .frame(maxWidth: Self.headerWidth, alignment: .leading)
                }
            }
            .padding(.horizontal, 60)
            .focusSection()

            // The actions in their own full-width row under the details. Down
            // from the details lands here, and Down from here on the row below.
            actionButtonsRow
                .padding(.horizontal, 60)
                .focusSection()

            if isSeries {
                seasonsSection
                    .focusSection()
            } else if isEpisode {
                nextUpSection
                    .focusSection()
            }

            if let people = item.people, !people.isEmpty {
                castSection(people)
            }

            Spacer().frame(height: 80)
        }
    }
}
