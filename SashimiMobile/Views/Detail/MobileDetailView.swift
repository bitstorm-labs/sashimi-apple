import SwiftUI
import SwiftData
import NukeUI

// swiftlint:disable file_length type_body_length
// MobileDetailView handles movies, series, and episodes in one view - splitting would fragment related display logic

struct MobileDetailView: View {
    /// "Request Missing Seasons" (Seerr) in the More menu of a show.
    @StateObject private var missingSeasons = SeerrMissingSeasonsOffer()
    // @State (tvOS parity): list/search endpoints omit heavy fields like
    // People, so the .task refresh swaps in the full item — with a plain
    // `let`, cast (and other detail-only fields) silently never showed for
    // items opened from search.
    @State var item: BaseItemDto
    var libraryName: String?
    // Keep existing detail navigation compatible with unscoped media items.
    // swiftlint:disable:next implicit_optional_initialization
    var serverID: String? = nil
    // Optional season selected by a Siri deep-link. The route opens the
    // parent series, then loads this season instead of defaulting to Next Up.
    // swiftlint:disable:next implicit_optional_initialization
    var initialSeasonID: String? = nil
    @State private var playingItem: BaseItemDto?
    @State private var startOverItem: BaseItemDto?
    @State private var overviewExpanded = false
    @State private var seasons: [BaseItemDto] = []
    @State private var episodes: [BaseItemDto] = []
    @State private var selectedSeason: BaseItemDto?
    @State private var nextEpisodeToPlay: BaseItemDto?
    @State private var isLoadingEpisodes = false
    @State private var isWatched: Bool = false
    @State private var hasProgress: Bool = false
    @State private var seriesCommunityRating: Double?
    /// The show's airing status, for a season's or episode's status pill.
    @State private var seriesStatus: String?
    @State private var seriesCriticRating: Int?
    @State private var showingEpisodeDetail: BaseItemDto?
    /// An episode card on the Mac and iPad pushes the episode's page (#781).
    @State private var episodePage: BaseItemDto?
    @State private var showingPersonDetail: PersonInfo?
    @State private var pendingServerMedia: ServerMediaResult?
    @State private var selectedServerMedia: ServerMediaResult?
    @State private var mediaInfo: MediaSourceInfo?
    @State private var navigateToSeriesItem: BaseItemDto?
    // Admin menu (tvOS parity): File Info / Refresh Metadata / Delete
    @State private var showingFileInfo = false
    @State private var showingDeleteConfirm = false
    @State private var isRefreshing = false
    @State private var adminError: String?
    @State private var seasonWatchRequest: SeasonWatchRequest?
    /// The season page (#760): Go to Season, or a season tab tapped again.
    @State private var seasonPage: BaseItemDto?
    /// Go to Series in More pushes the series fetched with the page.
    @State private var seriesPage: BaseItemDto?
    @State private var channelTarget: ChannelTarget?
    @State private var showingAddToList = false
    @ObservedObject private var session = SessionManager.shared
    @StateObject private var dismiss = DismissHolder()
    @ObservedObject private var downloadManager = DownloadManager.shared

    /// The client for the server this page's title is on.
    private var client: any MediaServerClient { session.screenClient(forServerID: serverID) }
    /// What that server can do; a Plex server hides what it can't.
    private var capabilities: ServerCapabilities { session.capabilities(forServerID: serverID) }
    /// Refresh Metadata / Delete for this viewer (administrators; `CanDelete`).
    private var serverActions: ItemServerActions { session.itemServerActions(for: item, serverID: serverID) }
    private var isSeries: Bool { item.type == .series }
    private var isEpisode: Bool { item.type == .episode }
    private var isMovie: Bool { item.type == .movie }
    /// The series whose seasons/episodes this page lists (self for a series,
    /// the parent for an episode) — drives the shared episode machinery.
    private var contentSeriesId: String {
        if isSeries {
            return item.id
        }
        return item.seriesId ?? item.parentId ?? item.id
    }
    /// The episode this page treats as "current": the open episode itself,
    /// or the series page's next-up.
    private var currentEpisodeId: String? {
        isEpisode ? item.id : nextEpisodeToPlay?.id
    }

    // YouTube detection via libraryName or path
    private var isYouTubeStyle: Bool {
        if let name = libraryName, name.lowercased().contains("youtube") {
            return true
        }
        return item.path?.lowercased().contains("youtube") ?? false
    }

    private var isYouTubeSeriesStyle: Bool {
        isSeries && isYouTubeStyle
    }

    private var seriesMetadataParts: [String] {
        var parts: [String] = []
        if let year = item.productionYear {
            parts.append(String(year))
        }
        if !seasons.isEmpty {
            parts.append(seasons.count == 1 ? String(localized: "1 Season") : String(localized: "\(seasons.count) Seasons"))
        }
        // Rating shown near the ratings row for series, not the meta text line
        return parts
    }

    /// Premiere date as "November 8, 2024" (tvOS parity)
    private var premiereDateLongText: String? {
        DateFormatting.formatLongDate(item.premiereDate)
    }

    /// "Ends at 9:41 PM" from now + what is left to watch (tvOS parity, accent-colored)
    private var endsAtText: String? {
        guard let ticks = item.runTimeTicks, ticks > 0 else { return nil }
        let remaining = ticks - (item.userData?.playbackPositionTicks ?? 0)
        guard remaining > 0 else { return nil }
        return String(localized: "Ends at \(ClockTime.time(Date().addingTimeInterval(Double(remaining) / 10_000_000)))")
    }

    private var isYouTubeChannelEpisode: Bool {
        isEpisode && isYouTubeStyle
    }

    var body: some View {
        ScrollView {
            // Rhythm: xxl between sections (info, episodes, cast), each
            // section's heading closer to its content (sm) than to the section
            // above, so it reads as that content's title.
            VStack(alignment: .leading, spacing: MobileSpacing.xxl) {
                // Main content section with logo, title, info
                VStack(alignment: .leading, spacing: MobileSpacing.xl) {
                    if isSeries {
                        seriesHeaderSection
                    } else if isEpisode {
                        episodeHeaderSection
                    } else {
                        movieHeaderSection
                    }

                    // Overview — expandable, URL-stripped (phone parity)
                    overviewSection
                }
                .padding(.horizontal, MobileSpacing.md)
                .padding(.top, MobileSpacing.sm)

                // Seasons & Episodes — series AND episode detail both get the
                // season-tab selector (phone parity); episodes title the list
                // "More Episodes".
                if isSeries || isEpisode {
                    seasonsSection
                }

                // Cast section
                if let people = item.people, !people.isEmpty {
                    castSection(people)
                }

                Spacer().frame(height: 40)
            }
        }
        .padSpotlightContentInset()
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        // The backdrop runs up behind the status bar and back button. Left to
        // adapt, a bright backdrop flips them to dark glyphs on the dark page;
        // keep them light.
        .toolbarColorScheme(.dark, for: .navigationBar)
        .background {
            PadDetailHeroBackground(serverID: serverID, trailerItem: item) { maxWidth in
                backdropImageURL(maxWidth: maxWidth)
            }
        }
        .themeSong(for: item)
        .holdsDismiss(in: dismiss)
        .fullScreenPlayer(item: $playingItem, serverID: serverID)
        .fullScreenPlayer(item: $startOverItem, serverID: serverID, startFromBeginning: true)
        .playerSheet(item: $showingEpisodeDetail) { episode in
            NavigationStack {
                AdaptiveDetailView(item: episode, libraryName: libraryName, serverID: serverID)
            }
        }
        .navigationDestination(item: $episodePage) { episode in
            AdaptiveDetailView(item: episode, libraryName: libraryName, serverID: serverID)
        }
        .playerSheet(item: $showingPersonDetail, onDismiss: presentPendingServerMedia) { person in
            NavigationStack {
                PersonDetailView(
                    person: person,
                    excludingItemID: item.id,
                    excludingTitleKey: ServerMediaResultGrouping.titleKey(for: item),
                    originatingServerID: serverID ?? SessionManager.shared.activeServerId,
                    onSelectSource: queueServerMedia
                )
            }
        }
        .fullScreenCover(item: $selectedServerMedia) { source in
            NavigationStack {
                ServerScopedMediaDetailView(source: source)
            }
        }
        .sheet(item: $channelTarget) { target in
            MobileAddToChannelSheet(target: target)
                .dismissesOnOutsideTap()
        }
        .sheet(isPresented: $showingAddToList) {
            MobileAddToListSheet(item: item)
                .dismissesOnOutsideTap()
        }
        .navigationDestination(item: $seasonPage) { season in
            MobileSeasonView(season: season, libraryName: libraryName, serverID: serverID, layout: .pad)
        }
        .navigationDestination(item: $seriesPage) { series in
            AdaptiveDetailView(item: series, libraryName: libraryName, serverID: serverID)
        }
        .seerrMissingSeasons(missingSeasons, item: item)
        .task {
            if NetworkMonitor.shared.isOnline,
               let freshItem = try? await client.getItem(itemId: item.id) {
                item = freshItem
                isWatched = freshItem.userData?.played ?? false
                hasProgress = freshItem.progressPercent > 0
            } else {
                isWatched = item.userData?.played ?? false
                hasProgress = item.progressPercent > 0
            }
            await loadContent()
        }
        .onChange(of: playingItem) { _, newValue in
            if newValue == nil {
                // Player was dismissed — wait for stop() to report progress, then refresh
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    await refreshPlaybackState()
                }
            }
        }
        // Posted once the stopped report has been delivered: the player
        // closes before that (#591), and on a slow server the one-second
        // guess above reads the position from before this viewing.
        .onReceive(NotificationCenter.default.publisher(for: .sashimiPlayedStateDidChange)) { note in
            guard let change = PlayedStateChange.from(note) else { return }
            Task { await applyPlayedStateChange(change) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .playbackDidStop)) { _ in
            Task { await refreshPlaybackState() }
        }
        .alert("File Info", isPresented: $showingFileInfo) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(mediaInfo?.path ?? item.path ?? String(localized: "Path not available"))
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
        .alert("Error", isPresented: .constant(adminError != nil)) {
            Button("OK") { adminError = nil }
        } message: {
            Text(adminError ?? "")
        }
    }

    private func openEpisode(_ episode: BaseItemDto) {
        switch EpisodeOpenStyle.current {
        case .push: episodePage = episode
        case .sheet: showingEpisodeDetail = episode
        }
    }

    private func queueServerMedia(_ source: ServerMediaResult) {
        pendingServerMedia = source
        showingPersonDetail = nil
    }

    private func presentPendingServerMedia() {
        guard let source = pendingServerMedia else { return }
        pendingServerMedia = nil
        selectedServerMedia = source
    }

    // MARK: - Admin Menu (tvOS parity)

    /// More (online only): Go to Series / Season and Add to Channel first
    /// (#760), then File Info / Refresh Metadata / Delete.
    private var moreMenu: some View {
        Menu {
            ForEach(menuEntries, id: \.title) { entry in
                Button {
                    open(entry)
                } label: {
                    Label(entry.title, systemImage: entry.systemImage)
                }
            }
            SeerrMissingSeasonsMenuItem(offer: missingSeasons)
            if !menuEntries.isEmpty || missingSeasons.target != nil {
                Divider()
            }
            Button {
                showingFileInfo = true
            } label: {
                Label("File Info", systemImage: "info.circle")
            }
            if serverActions.refreshMetadata {
                Button {
                    Task { await refreshMetadata() }
                } label: {
                    Label(isRefreshing ? LocalizedStringKey("Refreshing...") : LocalizedStringKey("Refresh Metadata"), systemImage: "arrow.clockwise")
                }
                .disabled(isRefreshing)
            }
            if serverActions.delete {
                Button(role: .destructive) {
                    showingDeleteConfirm = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(MobileTypography.scaled(20))
                .foregroundStyle(MobileColors.textSecondary)
        }
        .buttonStyle(.bordered)
        .tint(.white)
        .accessibilityLabel("More")
    }

    private var menuEntries: [DetailMenuEntry] {
        DetailMenuEntry.entries(for: item, canManageChannels: session.canManageChannels(serverID: serverID))
    }

    private func open(_ entry: DetailMenuEntry) {
        switch entry {
        case .goToSeries(let seriesId):
            // The page fetches its series as it loads; fetch it now if
            // More was opened before that finished.
            Task {
                if navigateToSeriesItem == nil {
                    navigateToSeriesItem = try? await client.getItem(itemId: seriesId)
                }
                seriesPage = navigateToSeriesItem
            }
        case .goToSeason(let seasonId, _):
            if let season = selectedSeason, season.id == seasonId {
                seasonPage = season
            } else {
                Task { seasonPage = try? await client.getItem(itemId: seasonId) }
            }
        case .addToChannel(let target):
            channelTarget = target
        }
    }

    private func openSeasonPage(_ season: BaseItemDto) {
        guard SeasonPageText.canOpen(season, isConnected: NetworkMonitor.shared.isConnected) else { return }
        seasonPage = season
    }

    private func refreshMetadata() async {
        guard serverActions.refreshMetadata else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            try await JellyfinClient.shared.refreshMetadata(itemId: item.id)
            // Give the server a beat, then pull the refreshed item.
            try? await Task.sleep(for: .seconds(2))
            if let fresh = try? await client.getItem(itemId: item.id) {
                item = fresh
            }
        } catch {
            adminError = String(localized: "Failed to refresh metadata: \(error.localizedDescription)")
        }
    }

    private func deleteItem() async {
        guard serverActions.delete else { return }
        do {
            try await JellyfinClient.shared.deleteItem(itemId: item.id)
            dismiss()
        } catch {
            adminError = String(localized: "Failed to delete: \(error.localizedDescription)")
        }
    }

    // MARK: - Series Header

    private var seriesHeaderSection: some View {
        VStack(alignment: .leading, spacing: MobileSpacing.sm) {
            // Series logo / YouTube channel art
            if isYouTubeSeriesStyle {
                // Circular channel art + cleaned title (matches tvOS)
                HStack(spacing: 12) {
                    if let channelArtURL = channelArtURL(for: item.id) {
                        LazyImage(request: SashimiImagePipeline.request(url: channelArtURL, serverID: serverID)) { state in
                            if let image = state.image {
                                image
                                    .resizable().scaledToFill()
                            } else {
                                Circle().fill(MobileColors.cardBackground)
                            }
                        }
                        .frame(width: 50, height: 50)
                        .clipShape(Circle())
                    }
                    Text(item.name.cleanedYouTubeTitle)
                        .font(MobileTypography.scaled(28, weight: .bold))
                        .foregroundStyle(MobileColors.textPrimary)
                }
            } else if let logoURL = logoImageURL(for: item.id) {
                    LazyImage(request: SashimiImagePipeline.request(url: logoURL, serverID: serverID)) { state in
                    if let image = state.image {
                        image
                            .resizable().scaledToFit()
                    } else if state.error != nil {
                        // No logo on the server: fall back to the title
                        Text(item.name)
                            .font(MobileTypography.scaled(28, weight: .bold))
                            .foregroundStyle(MobileColors.textPrimary)
                    }
                }
                .frame(maxHeight: 100)
                .frame(maxWidth: 300, alignment: .leading)
            } else {
                // Fallback to title if no logo
                Text(item.name)
                    .font(MobileTypography.scaled(28, weight: .bold))
                    .foregroundStyle(MobileColors.textPrimary)
            }

            // Metadata + ratings row. Wraps rather than clipping in a narrow
            // split-view column.
            WrappingHStack(spacing: MobileSpacing.sm) {
                let metaParts = seriesMetadataParts
                if !metaParts.isEmpty {
                    Text(metaParts.joined(separator: " • "))
                }

                ratingsRow

                if let status = SeriesStatus(item: item) {
                    SeriesStatusBadge(status: status)
                }
            }
            .font(MobileTypography.caption)
            .foregroundStyle(MobileColors.textSecondary)

            // Action buttons
            seriesActionButtons
                // A touch more air: the buttons are their own row under the metadata.
                .padding(.top, MobileSpacing.xs)
        }
    }

    // MARK: - Episode Header

    private var episodeHeaderSection: some View {
        VStack(alignment: .leading, spacing: MobileSpacing.sm) {
            // Series logo / YouTube channel art
            if isYouTubeChannelEpisode, let seriesId = item.seriesId {
                // Circular channel art (matches tvOS)
                HStack(spacing: 12) {
                    if let channelArtURL = channelArtURL(for: seriesId) {
                        LazyImage(request: SashimiImagePipeline.request(url: channelArtURL, serverID: serverID)) { state in
                            if let image = state.image {
                                image
                                    .resizable().scaledToFill()
                            } else {
                                Circle().fill(MobileColors.cardBackground)
                            }
                        }
                        .frame(width: 80, height: 80)
                        .clipShape(Circle())
                    }
                    Text((item.seriesName ?? "").cleanedYouTubeTitle)
                        .font(MobileTypography.scaled(20, weight: .semibold))
                        .foregroundStyle(MobileColors.textSecondary)
                }
            } else if let seriesId = item.seriesId, let logoURL = logoImageURL(for: seriesId) {
                        LazyImage(request: SashimiImagePipeline.request(url: logoURL, serverID: serverID)) { state in
                    if let image = state.image {
                        image
                            .resizable().scaledToFit()
                    }
                }
                .frame(maxHeight: 70)
                .frame(maxWidth: 250, alignment: .leading)
            } else if let seriesName = item.seriesName {
                Text(seriesName)
                    .font(MobileTypography.scaled(20, weight: .semibold))
                    .foregroundStyle(MobileColors.textSecondary)
            }

            // Episode title (no S#:E# for YouTube)
            HStack(spacing: 8) {
                if !isYouTubeChannelEpisode, let season = item.parentIndexNumber, let episode = item.indexNumber {
                    Text("S\(season):E\(episode)")
                        .font(MobileTypography.scaled(22, weight: .bold))
                        .foregroundStyle(MobileColors.textPrimary)
                    Text("•")
                        .foregroundStyle(MobileColors.textTertiary)
                }
                Text(item.name)
                    .font(MobileTypography.scaled(22, weight: .bold))
                    .foregroundStyle(MobileColors.textPrimary)
                    .lineLimit(2)
            }

            // Metadata row
            HStack(spacing: MobileSpacing.sm) {
                // Movies lead with the release year (right before the runtime);
                // episodes keep their full air date.
                if isMovie, let year = item.productionYear {
                    Text(String(year))
                } else if let premiereDateStr = item.premiereDate {
                    Text(formatPremiereDate(premiereDateStr))
                }

                if let runtime = item.runTimeTicks {
                    Text("•")
                    Text(formatRuntime(runtime))
                }
                if let ends = endsAtText {
                    Text("•")
                    Text(ends)
                        .foregroundStyle(MobileColors.accentText)
                }
            }
            .font(MobileTypography.caption)
            .foregroundStyle(MobileColors.textSecondary)

            // Ratings + media info (wraps in a narrow split-view column)
            WrappingHStack(spacing: MobileSpacing.sm) {
                ratingsRow
                mediaInfoBadges
                if let status = SeriesStatus(item: item, seriesStatus: seriesStatus) {
                    SeriesStatusBadge(status: status)
                }
            }

            // Action buttons
            episodeActionButtons
                // A touch more air: the buttons are their own row under the metadata.
                .padding(.top, MobileSpacing.xs)
        }
    }

    // MARK: - Movie Header

    private var movieHeaderSection: some View {
        VStack(alignment: .leading, spacing: MobileSpacing.sm) {
            // Movie logo or title
            if let logoURL = logoImageURL(for: item.id) {
                LazyImage(request: SashimiImagePipeline.request(url: logoURL, serverID: serverID)) { state in
                    if let image = state.image {
                        image
                            .resizable().scaledToFit()
                    }
                }
                .frame(maxHeight: 100)
                .frame(maxWidth: 300, alignment: .leading)
            } else {
                Text(item.name)
                    .font(MobileTypography.scaled(28, weight: .bold))
                    .foregroundStyle(MobileColors.textPrimary)
            }

            HStack(spacing: MobileSpacing.sm) {
                if let dateText = premiereDateLongText {
                    Text(dateText)
                } else if let year = item.productionYear {
                    Text(String(year))
                }

                if let runtime = item.runTimeTicks {
                    Text("•")
                    Text(formatRuntime(runtime))
                }

                if let ends = endsAtText {
                    Text("•")
                    Text(ends)
                        .foregroundStyle(MobileColors.accentText)
                }
            }
            .font(MobileTypography.caption)
            .foregroundStyle(MobileColors.textSecondary)

            WrappingHStack(spacing: MobileSpacing.sm) {
                ratingsRow
                mediaInfoBadges
            }

            if let genres = item.genres, !genres.isEmpty {
                Text(([item.officialRating].compactMap { $0 } + genres.prefix(3)).joined(separator: " • "))
                    .font(MobileTypography.caption)
                    .foregroundStyle(MobileColors.textSecondary)
            }

            movieActionButtons
                // A touch more air: the buttons are their own row under the metadata.
                .padding(.top, MobileSpacing.xs)
        }
    }

    // MARK: - Overview Section

    private func stripURLs(_ text: String) -> String {
        // swiftlint:disable:next force_try
        let regex = try! NSRegularExpression(pattern: "https?://\\S+", options: [])
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ViewBuilder
    private var overviewSection: some View {
        let cleanOverview = stripURLs(item.overview ?? "")
        if !cleanOverview.isEmpty {
            VStack(alignment: .leading, spacing: MobileSpacing.xs) {
                Text(cleanOverview)
                    .font(MobileTypography.body)
                    .foregroundStyle(MobileColors.textSecondary)
                    .lineLimit(overviewExpanded ? 50 : 4)

                Button {
                    withAnimation(.easeInOut(duration: MobileAnimation.normal)) {
                        overviewExpanded.toggle()
                    }
                } label: {
                    Text(overviewExpanded ? LocalizedStringKey("Show Less") : LocalizedStringKey("Show More"))
                        .font(MobileTypography.caption)
                        .foregroundStyle(MobileColors.link)
                }
            }
            // Keep the text in the left column so it doesn't run under the
            // right-side backdrop (expanded text just grows downward). Half
            // the page, not the screen: on a Mac (and in iPad split view) the
            // window is narrower than the display.
            .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in width * 0.5 }
        }
    }

    // MARK: - Ratings Row

    @ViewBuilder
    private var ratingsRow: some View {
        let communityRating = item.communityRating ?? seriesCommunityRating
        let criticRating = item.criticRating ?? seriesCriticRating

        if communityRating != nil || criticRating != nil {
            HStack(spacing: MobileSpacing.md) {
                if let rating = communityRating, rating > 0 {
                    HStack(spacing: 4) {
                        Image("TMDBLogo", label: Text("TMDb rating"))
                            .resizable().scaledToFit()
                            .frame(height: 16)
                        Text(String(format: "%.1f", rating))
                            .font(MobileTypography.scaled(14, weight: .bold))
                    }
                }

                if let critic = criticRating {
                    HStack(spacing: 4) {
                        Text("🍅")
                            .font(MobileTypography.scaled(14))
                        Text("\(critic)%")
                            .font(MobileTypography.scaled(14, weight: .bold))
                    }
                }
            }
            .foregroundStyle(MobileColors.textPrimary)
        }
    }

    // MARK: - Media Info Badges

    @ViewBuilder
    private var mediaInfoBadges: some View {
        if let info = mediaInfo {
            HStack(spacing: 6) {
                if let resolution = info.videoResolution {
                    mediaInfoBadge(resolution)
                }
                if let videoCodec = info.videoCodec {
                    mediaInfoBadge(formatCodec(videoCodec))
                }
                if let audioCodec = info.audioCodec, let channels = info.audioChannels {
                    audioInfoBadge(codec: audioCodec, channels: channels)
                }
                // The audio language that will play, plus the others (#828).
                if let chip = info.audioLanguageChip(
                    preferredLanguage: PlaybackSettings.shared.preferredAudioLanguage
                ) {
                    mediaInfoBadge(chip.text())
                }
            }
        }
    }

    /// Audio badge with the real Dolby/DTS wordmark where available (tvOS/phone parity)
    @ViewBuilder
    private func audioInfoBadge(codec: String, channels: Int) -> some View {
        if let logoName = audioCodecLogoName(codec) {
            HStack(spacing: 4) {
                Image(logoName)
                    .resizable().scaledToFit()
                    .frame(height: 10)
                Text(formatChannels(channels))
                    .font(MobileTypography.scaled(11, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 4).fill(MobileColors.cardBackground))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.3), lineWidth: 1))
        } else {
            mediaInfoBadge("\(formatCodec(codec)) \(formatChannels(channels))")
        }
    }

    private func audioCodecLogoName(_ codec: String) -> String? {
        switch codec.uppercased() {
        case "AC3": return "DolbyDigital"
        case "EAC3": return "DolbyDigitalPlus"
        case "TRUEHD": return "DolbyTrueHD"
        case "DTS", "DCA": return "DTS"
        default: return nil
        }
    }

    private func mediaInfoBadge(_ text: String) -> some View {
        Text(text)
            .font(MobileTypography.scaled(11, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(MobileColors.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.white.opacity(0.3), lineWidth: 1)
            )
    }

    private func formatCodec(_ codec: String) -> String {
        let upper = codec.uppercased()
        switch upper {
        case "HEVC", "H265": return "HEVC"
        case "H264", "AVC": return "H.264"
        case "AV1": return "AV1"
        case "AAC": return "AAC"
        case "AC3": return "DD"
        case "EAC3": return "DD+"
        case "TRUEHD": return "TrueHD"
        case "DTS": return "DTS"
        case "FLAC": return "FLAC"
        default: return upper
        }
    }

    private func formatChannels(_ channels: Int) -> String {
        switch channels {
        case 1: return String(localized: "Mono")
        case 2: return String(localized: "Stereo")
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(channels)ch"
        }
    }

    /// Shuffle: play a random episode of this series.
    private func shuffleEpisode() async {
        let seriesId = isSeries ? item.id : (item.seriesId ?? item.id)
        if let ep = try? await client.getRandomItem(parentId: seriesId, itemTypes: [.episode]) {
            DetailAmbience.stopForPlayback()
            playingItem = ep
        }
    }

    // MARK: - Action Buttons

    private var seriesActionButtons: some View {
        HStack(spacing: MobileSpacing.md) {
            if let nextEp = nextEpisodeToPlay {
                let epHasProgress = (nextEp.userData?.playbackPositionTicks ?? 0) > 0
                // Build the String first. Passing an interpolated literal to
                // Label picks the LocalizedStringKey overload, which formats
                // Int with grouping separators -- YouTube items use the year as
                // the season number, so it rendered as "S2,024:E1,234".
                // PhoneDetailView already does it this way.
                let epLabel: String = {
                    if let sNum = nextEp.parentIndexNumber, let eNum = nextEp.indexNumber {
                        return epHasProgress ? String(localized: "Resume S\(String(sNum)):E\(String(eNum))")
                            : String(localized: "Play S\(String(sNum)):E\(String(eNum))")
                    }
                    return epHasProgress ? String(localized: "Resume") : String(localized: "Play")
                }()

                Button {
                    DetailAmbience.stopForPlayback()
                    playingItem = nextEp
                } label: {
                    Label(epLabel, systemImage: "play.fill")
                        .font(MobileTypography.scaled(14, weight: .semibold))
                        .fixedSize()
                        .onServerTint()
                }
                .buttonStyle(.borderedProminent)
                .layoutPriority(1)

                if epHasProgress {
                    Button {
                        DetailAmbience.stopForPlayback()
                        startOverItem = nextEp
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(MobileTypography.scaled(20))
                            .foregroundStyle(MobileColors.textSecondary)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Start Over")
                    .tint(.white)
                }
            }

            Button {
                Task { await shuffleEpisode() }
            } label: {
                Label("Shuffle", systemImage: "shuffle")
                    .font(MobileTypography.scaled(14, weight: .semibold))
            }
            .buttonStyle(.bordered)

            if (item.localTrailerCount ?? 0) > 0 {
                Button {
                    Task { await playLocalTrailer() }
                } label: {
                    Image(systemName: "film")
                        .font(MobileTypography.scaled(20))
                        .foregroundStyle(MobileColors.textSecondary)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Play Trailer")
                .tint(.white)
            }

            watchedButton

            if (isSeries || !episodes.isEmpty) && NetworkMonitor.shared.isOnline && capabilities.downloads {
                BulkDownloadMenu(
                    seasonEpisodes: episodes,
                    seasonName: selectedSeason?.name,
                    seriesId: isSeries ? item.id : nil,
                    serverID: serverID
                )
            }

            if NetworkMonitor.shared.isOnline {
                addToListButton
                moreMenu
            }

            Spacer()
        }
    }

    private var episodeActionButtons: some View {
        HStack(spacing: MobileSpacing.md) {
            Button {
                DetailAmbience.stopForPlayback()
                playingItem = item
            } label: {
                Label(hasProgress ? "Resume" : "Play", systemImage: "play.fill")
                    .font(MobileTypography.scaled(14, weight: .semibold))
                    .fixedSize()
                    .onServerTint()
            }
            .buttonStyle(.borderedProminent)
            .layoutPriority(1)

            if hasProgress {
                Button {
                    DetailAmbience.stopForPlayback()
                    startOverItem = item
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(MobileTypography.scaled(20))
                        .foregroundStyle(MobileColors.textSecondary)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Start Over")
                .tint(.white)
            }

            watchedButton

            if NetworkMonitor.shared.isOnline {
                if capabilities.downloads {
                    DownloadButton(item: item, serverID: serverID, quality: nil, offersBulkOptions: true)
                }
                addToListButton
                moreMenu
            }

            Spacer()
        }
    }

    private var movieActionButtons: some View {
        HStack(spacing: MobileSpacing.md) {
            Button {
                DetailAmbience.stopForPlayback()
                playingItem = item
            } label: {
                Label(hasProgress ? "Resume" : "Play", systemImage: "play.fill")
                    .font(MobileTypography.scaled(14, weight: .semibold))
                    .fixedSize()
                    .onServerTint()
            }
            .buttonStyle(.borderedProminent)
            .layoutPriority(1)

            if hasProgress {
                Button {
                    DetailAmbience.stopForPlayback()
                    startOverItem = item
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(MobileTypography.scaled(20))
                        .foregroundStyle(MobileColors.textSecondary)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Start Over")
                .tint(.white)
            }

            if (item.localTrailerCount ?? 0) > 0 {
                Button {
                    Task { await playLocalTrailer() }
                } label: {
                    Image(systemName: "film")
                        .font(MobileTypography.scaled(20))
                        .foregroundStyle(MobileColors.textSecondary)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Play Trailer")
                .tint(.white)
            }

            watchedButton

            if NetworkMonitor.shared.isOnline {
                if capabilities.downloads {
                    DownloadButton(item: item, serverID: serverID, quality: nil)
                }
                addToListButton
                moreMenu
            }

            Spacer()
        }
    }

    /// Play the item's local trailer inline (Trailarr). The button only appears
    /// when a local trailer exists (LocalTrailerCount > 0), matching Roku.
    private func playLocalTrailer() async {
        // Matches tvOS: stopped before the network round-trip, not after —
        // otherwise the theme keeps playing through the whole
        // getLocalTrailers() fetch and never stops at all if it fails.
        DetailAmbience.stopForPlayback()
        if let trailer = try? await client.getLocalTrailers(itemId: item.id).first {
            playingItem = trailer
        }
    }

    /// Add to List, right before More (shared lists). Lists live on the
    /// active server only.
    @ViewBuilder
    private var addToListButton: some View {
        if capabilities.lists, serverID == nil || serverID == SessionManager.shared.activeServerId {
            Button {
                showingAddToList = true
            } label: {
                Image(systemName: "text.badge.plus")
                    .font(MobileTypography.scaled(20))
                    .foregroundStyle(MobileColors.textSecondary)
            }
            .buttonStyle(.bordered)
            .tint(.white)
            .accessibilityLabel("Add to List")
        }
    }

    /// Watched: a plain toggle for this item only (#760).
    private var watchedButton: some View {
        Button {
            Task { await toggleWatched() }
        } label: {
            Image(systemName: isWatched ? "checkmark.circle.fill" : "checkmark.circle")
                .font(MobileTypography.scaled(20))
                .foregroundStyle(isWatched ? MobileColors.accent : MobileColors.textSecondary)
        }
        .buttonStyle(.bordered)
        .tint(.white)
        .accessibilityLabel(isWatched ? LocalizedStringKey("Watched") : LocalizedStringKey("Mark Watched"))
    }

    // MARK: - Seasons Section

    private var seasonsSection: some View {
        // lg above the "Episodes" heading, sm below it (to the cards).
        VStack(alignment: .leading, spacing: MobileSpacing.lg) {
            if !seasons.isEmpty {
                // Season tabs
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: MobileSpacing.sm) {
                        ForEach(seasons) { season in
                            Button {
                                // Tapping the season already shown opens its page (#760).
                                if selectedSeason?.id == season.id {
                                    openSeasonPage(season)
                                    return
                                }
                                selectedSeason = season
                                Task {
                                    await loadEpisodesForSeason(seriesId: contentSeriesId, season: season)
                                }
                            } label: {
                                Text(season.name)
                                    .font(.system(size: 14, weight: selectedSeason?.id == season.id ? .bold : .medium))
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background(selectedSeason?.id == season.id ? MobileColors.accent : MobileColors.cardBackground)
                                    .foregroundStyle(selectedSeason?.id == season.id ? .black : .white)
                                    .clipShape(Capsule())
                            }
                            .seasonTabMenu(
                                for: season,
                                action: seasonWatchAction(for: season),
                                request: $seasonWatchRequest
                            ) {
                                openSeasonPage(season)
                            }
                        }
                    }
                    .padding(.horizontal, MobileSpacing.md)
                }
            }

            // Episodes
            if isLoadingEpisodes {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .frame(height: 150)
            } else if !episodes.isEmpty {
                VStack(alignment: .leading, spacing: MobileSpacing.sm) {
                    Text(isEpisode ? LocalizedStringKey("More Episodes") : LocalizedStringKey("Episodes"))
                        .font(MobileTypography.headline)
                        .foregroundStyle(MobileColors.textPrimary)
                        .padding(.horizontal, MobileSpacing.md)

                    // Opens on the current episode (next up, or the one this
                    // page is for), as the tvOS and Roku rows do — the row
                    // used to sit at E1 however far into a season you were.
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: MobileSpacing.md) {
                                ForEach(episodes) { episode in
                                    MobileEpisodeCard(
                                        episode: episode,
                                        isCurrentEpisode: episode.id == currentEpisodeId,
                                        isYouTube: isYouTubeStyle,
                                        serverID: serverID
                                    ) {
                                        openEpisode(episode)
                                    }
                                    .contextMenu {
                                        // Right-click / long-press: the episode download
                                        // menu (#744). The menu acts on the active server.
                                        if serverID == nil { ItemContextMenu(item: episode) }
                                    }
                                    .id(episode.id)
                                }
                            }
                            .padding(.horizontal, MobileSpacing.md)
                        }
                        .onAppear { scrollToCurrentEpisode(proxy) }
                        .onChange(of: episodes.map(\.id)) { _, _ in scrollToCurrentEpisode(proxy) }
                        .onChange(of: currentEpisodeId) { _, _ in scrollToCurrentEpisode(proxy) }
                    }
                }
            }
        }
    }

    /// Brings the current episode to the front of the row, if it is in the
    /// season being shown (another season's tab shows that season from E1).
    private func scrollToCurrentEpisode(_ proxy: ScrollViewProxy) {
        guard let id = currentEpisodeId, episodes.contains(where: { $0.id == id }) else { return }
        // After layout: a LazyHStack has no frame for the card on the first pass.
        DispatchQueue.main.async {
            proxy.scrollTo(id, anchor: .leading)
        }
    }

    // MARK: - Cast Section

    private func castSection(_ people: [PersonInfo]) -> some View {
        let cast = PersonInfo.sortedForDisplay(people, limit: 20)

        return VStack(alignment: .leading, spacing: MobileSpacing.sm) {
            Text("Cast & Crew")
                .font(MobileTypography.headline)
                .foregroundStyle(MobileColors.textPrimary)
                .padding(.horizontal, MobileSpacing.md)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: MobileSpacing.md) {
                    ForEach(cast) { person in
                        MobileCastCard(person: person, serverID: serverID) {
                            // The person page is a filmography, which Plex has no route for.
                            if capabilities.personFilmography { showingPersonDetail = person }
                        }
                    }
                }
                .padding(.horizontal, MobileSpacing.md)
            }
        }
    }

    // MARK: - Data Loading

    private func loadContent() async {
        if isSeries {
            await loadSeriesContent()
        } else if isEpisode {
            await loadEpisodeContent()
        }

        guard NetworkMonitor.shared.isOnline else { return }

        if !isSeries {
            await loadMediaInfo()
        }

        if isEpisode, let seriesId = item.seriesId {
            navigateToSeriesItem = try? await client.getItem(itemId: seriesId)
        }
    }

    private func loadMediaInfo() async {
        do {
            let playbackInfo = try await client.getPlaybackInfo(itemId: item.id, itemType: item.type, engine: .avFoundation)
            mediaInfo = playbackInfo.mediaSources?.first
        } catch {
            // Not critical
        }
    }

    private func loadSeriesContent() async {
        guard NetworkMonitor.shared.isOnline else {
            await loadOfflineSeriesContent()
            return
        }
        do {
            seasons = try await client.getSeasons(seriesId: item.id)
            let requestedSeason = initialSeasonID.flatMap { seasonID in
                seasons.first { $0.id == seasonID }
            }
            await findNextEpisodeToPlay(preferredSeasonID: requestedSeason?.id)

            if let requestedSeason {
                selectedSeason = requestedSeason
                await loadEpisodesForSeason(seriesId: item.id, season: requestedSeason)
            } else if let nextEp = nextEpisodeToPlay, let seasonId = nextEp.seasonId {
                selectedSeason = seasons.first { $0.id == seasonId }
                if let season = selectedSeason {
                    await loadEpisodesForSeason(seriesId: item.id, season: season)
                }
            } else if let firstSeason = seasons.first {
                selectedSeason = firstSeason
                await loadEpisodesForSeason(seriesId: item.id, season: firstSeason)
            }
        } catch {
            await loadOfflineSeriesContent()
        }
    }

    private func loadOfflineSeriesContent() async {
        let downloaded = offlineEpisodes(for: item.id)
        guard !downloaded.isEmpty else { return }

        // Build synthetic season items from downloaded episodes
        let seasonNumbers = Array(Set(downloaded.compactMap { $0.seasonNumber })).sorted()
        seasons = seasonNumbers.map { num in
            BaseItemDto(
                id: "offline-season-\(num)",
                name: String(localized: "Season \(String(num))"),
                type: .season,
                seriesName: nil, seriesId: item.id, seasonId: nil, parentId: nil,
                indexNumber: num, parentIndexNumber: nil, overview: nil, runTimeTicks: nil,
                userData: nil, imageTags: nil, backdropImageTags: nil, parentBackdropImageTags: nil,
                primaryImageAspectRatio: nil, mediaType: nil, libraryName: nil, productionYear: nil,
                communityRating: nil, officialRating: nil, genres: nil, taglines: nil,
                people: nil, criticRating: nil, premiereDate: nil, chapters: nil,
                path: nil, remoteTrailers: nil, localTrailerCount: nil, mediaStreams: nil
            )
        }

        if let firstSeason = seasons.first {
            selectedSeason = firstSeason
            episodes = downloaded
                .filter { $0.seasonNumber == firstSeason.indexNumber }
                .map { $0.asBaseItemDto }
        }
    }

    private func offlineEpisodes(for seriesId: String) -> [DownloadedItem] {
        guard let container = DownloadManager.shared.modelContainer else { return [] }
        let context = ModelContext(container)
        let predicate = #Predicate<DownloadedItem> { $0.statusRaw == "completed" }
        let descriptor = FetchDescriptor<DownloadedItem>(predicate: predicate)
        guard let items = try? context.fetch(descriptor) else { return [] }
        return OfflineSeriesEpisodes.episodes(
            in: items,
            seriesId: seriesId,
            // An episode page asks for its own show: match that show's name.
            seriesName: item.type == .series ? item.name : item.seriesName,
            serverID: serverID ?? SessionManager.shared.activeServerId
        )
    }

    private func loadEpisodeContent() async {
        guard let seriesId = item.seriesId else { return }
        do {
            // Get series ratings as fallback
            let series = try? await client.getItem(itemId: seriesId)
            seriesCommunityRating = series?.communityRating
            seriesCriticRating = series?.criticRating
            seriesStatus = series?.status

            // Full season list so episode detail gets the season selector
            // (phone parity), defaulting to this episode's own season.
            seasons = (try? await client.getSeasons(seriesId: seriesId)) ?? []
            if let seasonId = item.seasonId {
                selectedSeason = seasons.first { $0.id == seasonId }
                episodes = try await client.getEpisodes(seriesId: seriesId, seasonId: seasonId)
            }
        } catch {
            // Silently fail
        }
    }

    private func loadEpisodesForSeason(seriesId: String, season: BaseItemDto) async {
        isLoadingEpisodes = true
        if NetworkMonitor.shared.isOnline {
            do {
                let loaded = try await client.getEpisodes(seriesId: seriesId, seasonId: season.id)
                // Another chip was tapped meanwhile: its own load fills the list.
                guard SeasonEpisodesLoad.applies(loadedSeasonID: season.id, selectedSeasonID: selectedSeason?.id) else { return }
                episodes = loaded
                isLoadingEpisodes = false
                return
            } catch {
                // Fall through to offline
            }
        }
        guard SeasonEpisodesLoad.applies(loadedSeasonID: season.id, selectedSeasonID: selectedSeason?.id) else { return }
        let downloaded = offlineEpisodes(for: seriesId)
        episodes = downloaded
            .filter { $0.seasonNumber == season.indexNumber }
            .map { $0.asBaseItemDto }
        isLoadingEpisodes = false
    }

    private func findNextEpisodeToPlay(preferredSeasonID: String? = nil) async {
        nextEpisodeToPlay = nil
        do {
            let nextUpItems = try await client.getNextUp(limit: 50)
            if let next = nextUpItems.first(where: {
                $0.seriesId == contentSeriesId
                    && (preferredSeasonID == nil || $0.seasonId == preferredSeasonID)
            }) {
                nextEpisodeToPlay = next
                return
            }
            let seasonsToCheck = preferredSeasonID
                .flatMap { seasonID in seasons.filter { $0.id == seasonID } }
                ?? seasons
            for season in seasonsToCheck.specialsLast {
                let eps = try await client.getEpisodes(
                    seriesId: contentSeriesId,
                    seasonId: season.id
                )
                if let firstUnwatched = eps.first(where: { !($0.userData?.played ?? false) }) {
                    nextEpisodeToPlay = firstUnwatched
                    return
                }
            }
        } catch {
            // Silently fail
        }
    }

    // MARK: - Season watched state

    private func seasonWatchAction(for season: BaseItemDto) -> SeasonWatchAction {
        // `episodes` only describes the selected season, and only once loaded.
        let loaded = season.id == selectedSeason?.id && !isLoadingEpisodes ? episodes : nil
        return SeasonWatchAction.resolve(season: season, loadedEpisodes: loaded)
    }

    private func applySeasonWatch(_ request: SeasonWatchRequest) async {
        do {
            try await request.action.apply(seasonId: request.season.id, using: client)
        } catch {
            adminError = SeasonWatchAction.failureMessage
            return
        }
        await reloadAfterSeasonWatchChange()
    }

    /// Refresh what a season-wide played change touches (watched badges, the
    /// season list, Next Up / Play), staying on the season on screen.
    private func reloadAfterSeasonWatchChange() async {
        if let freshItem = try? await client.getItem(itemId: item.id) {
            isWatched = freshItem.userData?.played ?? false
            hasProgress = freshItem.progressPercent > 0 && !isWatched
        }
        if let reloaded = try? await client.getSeasons(seriesId: contentSeriesId) {
            seasons = reloaded
            selectedSeason = reloaded.first { $0.id == selectedSeason?.id } ?? selectedSeason
        }
        if let season = selectedSeason {
            await loadEpisodesForSeason(seriesId: contentSeriesId, season: season)
        }
        if isSeries {
            await findNextEpisodeToPlay()
        }
    }

    private func refreshPlaybackState() async {
        guard let freshItem = try? await client.getItem(itemId: item.id) else { return }
        // "Ends at" counts from the item's own position.
        item = freshItem
        isWatched = freshItem.userData?.played ?? false
        hasProgress = freshItem.progressPercent > 0
        // For series, also refresh next-up episode
        if isSeries {
            await findNextEpisodeToPlay()
        }
    }

    /// A watched mark made anywhere (the episode page over this one, a context
    /// menu, a season or series mark) shows on this page's episodes (#750).
    private func applyPlayedStateChange(_ change: PlayedStateChange) async {
        if change.itemId == item.id {
            isWatched = change.played
            if change.played { hasProgress = false }
        }
        let seasonId = selectedSeason?.id
        guard NetworkMonitor.shared.isOnline,
              let fresh = await change.refreshedEpisodes(
                showing: episodes,
                containerIds: [item.id, item.seriesId, item.seasonId],
                seriesId: contentSeriesId,
                seasonId: seasonId,
                client: client
              ),
              selectedSeason?.id == seasonId else { return }
        episodes = fresh
    }

    private func toggleWatched() async {
        let newState = !isWatched
        isWatched = newState
        if newState {
            hasProgress = false
        }
        do {
            if newState {
                try await client.markPlayed(itemId: item.id)
            } else {
                try await client.markUnplayed(itemId: item.id)
            }
        } catch {
            isWatched = !newState
        }
    }

    // MARK: - URLs

    /// `heroWidth` is the picture's drawn width in pixels (frame x scale).
    private func backdropImageURL(maxWidth heroWidth: Int) -> URL? {
        // Offline: use local files
        if !NetworkMonitor.shared.isOnline {
            // For series, check first downloaded episode's backdrop
            if isSeries {
                let downloaded = offlineEpisodes(for: item.id)
                if let firstEp = downloaded.first {
                    return OfflineImageHelper.backdropURL(for: firstEp.itemId, serverID: firstEp.serverID)
                        ?? OfflineImageHelper.thumbnailURL(for: firstEp.itemId, serverID: firstEp.serverID)
                }
            }
            return OfflineImageHelper.backdropURL(for: item.id, serverID: serverID)
                ?? OfflineImageHelper.thumbnailURL(for: item.id, serverID: serverID)
        }

        guard let serverURL = detailServerURL else { return nil }

        // Tagged so a changed server image is a new cache key.
        func url(_ itemId: String, _ type: String, _ maxWidth: Int) -> URL? {
            client.syncImageURL(
                itemId: itemId,
                imageType: type,
                maxWidth: maxWidth,
                tag: item.imageTag(for: type, itemId: itemId),
                serverURL: serverURL
            )
        }

        let hero = DetailHero.mobileImage(for: item, isYouTubeSeries: isYouTubeSeriesStyle)
        return url(hero.itemId, hero.type, heroWidth)
    }

    private func logoImageURL(for itemId: String) -> URL? {
        // Built via the client (not raw UserDefaults) and NOT gated on
        // NetworkMonitor: a false negative at view-build time permanently
        // hid the logo even though every other image loaded fine.
        client.syncImageURL(
            itemId: itemId,
            imageType: "Logo",
            maxWidth: ImageSizing.mobileLogoWidth,
            // Deliberately untagged: OfflineShowView looks this exact URL up
            // cache-only (`returnCacheDataDontLoad`) with no tag to hand.
            tag: nil,
            serverURL: detailServerURL
        )
    }

    private func channelArtURL(for itemId: String) -> URL? {
        // Not gated on NetworkMonitor, for the logo's reason above: a false
        // "offline" at view-build time hid the art for good. Offline, the
        // image simply comes from the cache or shows its placeholder.
        client.syncImageURL(
            itemId: itemId,
            imageType: "Primary",
            maxWidth: ImageSizing.pixelWidth(points: 80),
            tag: item.imageTag(for: "Primary", itemId: itemId),
            serverURL: detailServerURL
        )
    }

    private var detailServerURL: URL? {
        if let serverID {
            return SessionManager.shared.servers.first(where: { $0.id == serverID })?.url
        }
        return SessionManager.shared.serverURL
    }

    // MARK: - Formatting

    private func formatRuntime(_ ticks: Int64) -> String {
        let seconds = ticks / 10_000_000
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        return hours > 0 ? String(localized: "\(hours)h \(minutes)m") : String(localized: "\(minutes) min")
    }

    private func formatPremiereDate(_ dateStr: String) -> String {
        DateFormatting.formatLongDate(dateStr) ?? ""
    }
}

// MARK: - Episode Card

struct MobileEpisodeCard: View {
    let episode: BaseItemDto
    var isCurrentEpisode: Bool = false
    var isYouTube: Bool = false
    var serverID: String?
    /// The episode's still from its download (offline show page); replaces
    /// the server image.
    var artwork: Image?
    let action: () -> Void

    private var imageURL: URL? {
        if !NetworkMonitor.shared.isOnline {
            return OfflineImageHelper.thumbnailURL(for: episode.id, serverID: serverID)
        }
        let serverURL: URL?
        if let serverID {
            serverURL = SessionManager.shared.servers.first(where: { $0.id == serverID })?.url
        } else {
            serverURL = SessionManager.shared.serverURL
        }
        guard let serverURL else { return nil }
        return SessionManager.shared.screenClient(forServerID: serverID).syncImageURL(
            itemId: episode.id,
            imageType: "Primary",
            maxWidth: ImageSizing.pixelWidth(points: 180),
            tag: episode.imageTag(for: "Primary", itemId: episode.id),
            serverURL: serverURL
        )
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: MobileSpacing.xs) {
                ZStack(alignment: .bottomLeading) {
                    // Thumbnail
                    if let artwork {
                        artwork
                            .resizable().scaledToFill()
                    } else if let url = imageURL {
                        LazyImage(request: SashimiImagePipeline.request(url: url, serverID: serverID)) { state in
                            if let image = state.image {
                                image
                                    .resizable().scaledToFill()
                            } else {
                                Rectangle()
                                    .fill(MobileColors.cardBackground)
                            }
                        }
                    } else {
                        Rectangle()
                            .fill(MobileColors.cardBackground)
                    }

                    // Progress bar
                    if episode.progressPercent > 0 {
                        VStack {
                            Spacer()
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Rectangle()
                                        .fill(MobileColors.progressBackground)
                                    Rectangle()
                                        .fill(MobileColors.accent)
                                        // progressPercent is a 0-1 fraction, not 0-100
                                        .frame(width: geo.size.width * CGFloat(episode.progressPercent))
                                }
                            }
                            .frame(height: 3)
                        }
                    }

                    // Watched checkmark
                    if episode.userData?.played == true {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.black, Color(red: 0.29, green: 0.73, blue: 0.47))
                            .font(.system(size: 18))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .padding(6)
                    }
                }
                .frame(width: 180, height: 100)
                .offlineIndicator(itemId: episode.id, serverID: serverID)
                .clipShape(RoundedRectangle(cornerRadius: MobileCornerRadius.small))
                .currentEpisodeHighlight(isCurrentEpisode)

                // Episode info
                VStack(alignment: .leading, spacing: 2) {
                    Text(episode.name)
                        .font(MobileTypography.scaled(13, weight: .medium))
                        .foregroundStyle(MobileColors.textPrimary)
                        .lineLimit(1)

                    HStack(spacing: 4) {
                        if !isYouTube, let ep = episode.indexNumber {
                            Text("E\(ep)")
                        }
                        if let aired = shortAirDateText {
                            let prefix = (!isYouTube && episode.indexNumber != nil) ? "• " : ""
                            Text("\(prefix)\(aired)")
                        }
                        if let runtime = episode.runTimeTicks {
                            let prefix = (isYouTube && shortAirDateText == nil) ? "" : "• "
                            Text("\(prefix)\(runtime / 10_000_000 / 60) min")
                        }
                    }
                    .font(MobileTypography.scaled(11))
                    .foregroundStyle(MobileColors.textTertiary)
                }
                .frame(width: 180, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .macHoverHighlight()
    }

    /// Air date as "Nov 8, 2024" (phone parity)
    private var shortAirDateText: String? {
        DateFormatting.formatMediumDate(episode.premiereDate)
    }
}

// MARK: - Cast Card

struct MobileCastCard: View {
    let person: PersonInfo
    var serverID: String?
    let action: () -> Void

    private var imageURL: URL? {
        guard person.primaryImageTag != nil else { return nil }
        let serverURL = serverID.flatMap { id in
            SessionManager.shared.servers.first(where: { $0.id == id })?.url
        } ?? SessionManager.shared.serverURL
        return SessionManager.shared.screenClient(forServerID: serverID).personImageURL(
            personId: person.id,
            maxWidth: ImageSizing.pixelWidth(points: 70),
            tag: person.primaryImageTag,
            serverURL: serverURL
        )
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: MobileSpacing.xs) {
                if let url = imageURL {
                    LazyImage(request: SashimiImagePipeline.request(url: url, serverID: serverID)) { state in
                        if let image = state.image {
                            image
                                .resizable().scaledToFill()
                        } else {
                            placeholderCircle
                        }
                    }
                    .frame(width: 70, height: 70)
                    .clipShape(Circle())
                } else {
                    placeholderCircle
                }

                Text(person.name)
                    .font(MobileTypography.scaled(11, weight: .medium))
                    .foregroundStyle(MobileColors.textPrimary)
                    .lineLimit(1)

                if let role = person.displayRole {
                    Text(role)
                        .font(.system(size: 10))
                        .foregroundStyle(MobileColors.textTertiary)
                        .lineLimit(1)
                }
            }
            .frame(width: 80)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(person.displayRole.map { "\(person.name), \($0)" } ?? person.name)
        .accessibilityHint("Show other movies and shows with this person")
        .macHoverHighlight()
    }

    private var placeholderCircle: some View {
        Circle()
            .fill(MobileColors.cardBackground)
            .frame(width: 70, height: 70)
            .overlay {
                Image(systemName: "person.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(MobileColors.textTertiary)
            }
    }
}
