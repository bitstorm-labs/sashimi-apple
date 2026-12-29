import SwiftUI
import Nuke
import NukeUI

// swiftlint:disable file_length type_body_length
// MobileDetailView handles movies, series, and episodes in one view - splitting would fragment related display logic

struct MobileDetailView: View {
    /// "Request Missing Seasons" (Seerr) in the More menu of a show.
    @StateObject private var missingSeasons = SeerrMissingSeasonsOffer()
    /// What the page shows and does; this view only lays it out.
    @StateObject private var model: DetailContentModel
    var libraryName: String?
    var serverID: String?
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var playingItem: BaseItemDto?
    @State private var startOverItem: BaseItemDto?
    /// The highest button's height.
    @ScaledMetric private var buttonLineHeight: CGFloat = 38.5
    @State private var overviewExpanded = false
    @State private var showingEpisodeDetail: BaseItemDto?
    /// An episode card on the Mac and iPad pushes the episode's page (#781).
    @State private var episodePage: BaseItemDto?
    @State private var showingPersonDetail: PersonInfo?
    @State private var pendingServerMedia: ServerMediaResult?
    @State private var selectedServerMedia: ServerMediaResult?
    // Admin menu (tvOS parity): File Info / Refresh Metadata / Delete
    @State private var showingFileInfo = false
    /// Edit Metadata or Edit Artwork.
    @State private var editRequest: TitleEditRequest?
    @State private var showingDeleteConfirm = false
    @State private var seasonWatchRequest: SeasonWatchRequest?
    /// The season page (#760): Go to Season, or a season tab tapped again.
    @State private var seasonPage: BaseItemDto?
    /// Go to Series in More pushes the series fetched with the page.
    @State private var seriesPage: BaseItemDto?
    @State private var channelTarget: ChannelTarget?
    @State private var showingAddToList = false
    @ObservedObject private var session = SessionManager.shared
    /// "Ends at" follows 24-Hour Time.
    @ObservedObject private var playbackSettings = PlaybackSettings.shared
    @StateObject private var dismiss = DismissHolder()
    @ObservedObject private var downloadManager = DownloadManager.shared

    /// `initialSeasonID` is the season a Siri deep-link asked for: the route
    /// opens the parent series on it instead of on Next Up's.
    init(item: BaseItemDto, libraryName: String? = nil, serverID: String? = nil, initialSeasonID: String? = nil) {
        self.libraryName = libraryName
        self.serverID = serverID
        _model = StateObject(wrappedValue: DetailContentModel(item: item, serverID: serverID, initialSeasonID: initialSeasonID))
    }

    private var item: BaseItemDto { model.item }
    /// What that server can do; a Plex server hides what it can't.
    private var capabilities: ServerCapabilities { session.capabilities(forServerID: serverID) }

    private var isYouTubeStyle: Bool { DetailContentModel.isYouTube(item, libraryName: libraryName) }

    private var isYouTubeSeriesStyle: Bool {
        model.isSeries && isYouTubeStyle
    }

    private var seriesMetadataParts: [String] {
        var parts: [String] = []
        if let year = item.productionYear {
            parts.append(String(year))
        }
        if !model.seasons.isEmpty {
            parts.append(model.seasons.count == 1 ? String(localized: "1 Season") : String(localized: "\(model.seasons.count) Seasons"))
        }
        // Rating shown near the ratings row for series, not the meta text line
        return parts
    }

    /// Premiere date as "November 8, 2024" (tvOS parity)
    private var premiereDateLongText: String? {
        DateFormatting.formatLongDate(item.premiereDate)
    }

    private var isYouTubeChannelEpisode: Bool {
        model.isEpisode && isYouTubeStyle
    }

    /// Something is open over the page.
    private var isCovered: Bool {
        playingItem != nil || startOverItem != nil || showingEpisodeDetail != nil || showingPersonDetail != nil
            || selectedServerMedia != nil || channelTarget != nil || seasonWatchRequest != nil
            || showingAddToList || showingFileInfo || showingDeleteConfirm || editRequest != nil
            || missingSeasons.presented != nil
    }

    var body: some View {
        ScrollView {
            // Rhythm: xxl between sections (info, episodes, cast), each
            // section's heading closer to its content (sm) than to the section
            // above, so it reads as that content's title.
            VStack(alignment: .leading, spacing: MobileSpacing.xxl) {
                // Main content section with logo, title, info
                VStack(alignment: .leading, spacing: MobileSpacing.xl) {
                    if model.isSeries {
                        seriesHeaderSection
                    } else if model.isEpisode {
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
                if model.isSeries || model.isEpisode {
                    seasonsSection
                }

                // Cast section
                if let people = item.people, !people.isEmpty {
                    castSection(people)
                }

                Spacer().frame(height: 40)
            }
            // Or a page with nothing that fills the width sits in the middle.
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padSpotlightContentInset()
        .readingTextSize()
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        // The backdrop runs up behind the status bar and back button. Left to
        // adapt, a bright backdrop flips them to dark glyphs on the dark page;
        // keep them light.
        .toolbarColorScheme(.dark, for: .navigationBar)
        .background {
            PadDetailHeroBackground(serverID: serverID, trailerItem: item) { maxWidth in
                model.heroURL(maxWidth: maxWidth, isYouTube: isYouTubeStyle)
            }
        }
        .themeSong(for: item)
        .holdsDismiss(in: dismiss)
        .fullScreenPlayer(item: $playingItem, serverID: serverID)
        .fullScreenPlayer(item: $startOverItem, serverID: serverID, startFromBeginning: true)
        .finishesPlayPress($model.playPress, when: model.nextPlay, hasMovedOn: isCovered, perform: finishPlayPress)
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
            await model.load()
        }
        .onChange(of: playingItem) { _, newValue in
            if newValue == nil {
                // Player was dismissed — wait for stop() to report progress, then refresh
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    await model.refreshPlaybackState()
                }
            }
        }
        // Posted once the stopped report has been delivered: the player
        // closes before that (#591), and on a slow server the one-second
        // guess above reads the position from before this viewing.
        .onReceive(NotificationCenter.default.publisher(for: .sashimiPlayedStateDidChange)) { note in
            guard let change = PlayedStateChange.from(note) else { return }
            Task { await model.applyPlayedStateChange(change) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .playbackDidStop)) { _ in
            Task { await model.refreshPlaybackState() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sashimiTitleDidChange)) { note in
            guard let id = note.object as? String else { return }
            Task { await model.titleDidChange(id: id) }
        }
        .titleEditor($editRequest)
        .alert("File Info", isPresented: $showingFileInfo) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(model.mediaInfo?.path ?? item.path ?? String(localized: "Path not available"))
        }
        .confirmationDialog("Delete Item", isPresented: $showingDeleteConfirm, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task { if await model.deleteItem() { dismiss() } }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Are you sure you want to delete this item? This cannot be undone.")
        }
        .seasonWatchConfirmation($seasonWatchRequest) { request in
            Task { await model.applySeasonWatch(request) }
        }
        .alert("Error", isPresented: .constant(model.errorMessage != nil)) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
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
    /// (#760), then Favorite, File Info / Refresh Metadata / Delete.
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
            if capabilities.favorites {
                DetailFavoriteMenuItem(model: model)
            }
            Button {
                showingFileInfo = true
            } label: {
                Label("File Info", systemImage: "info.circle")
            }
            TitleEditMenuItems(item: item, serverID: serverID) { editRequest = $0 }
            if model.serverActions.refreshMetadata {
                Button {
                    Task { await model.refreshMetadata() }
                } label: {
                    Label(model.isRefreshing ? LocalizedStringKey("Refreshing...") : LocalizedStringKey("Refresh Metadata"), systemImage: "arrow.clockwise")
                }
                .disabled(model.isRefreshing)
            }
            if model.serverActions.delete {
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
            Task { seriesPage = await model.loadedSeries(id: seriesId) }
        case .goToSeason(let seasonId, _):
            Task { seasonPage = await model.season(id: seasonId) }
        case .addToChannel(let target):
            channelTarget = target
        }
    }

    private func openSeasonPage(_ season: BaseItemDto) {
        guard SeasonPageText.canOpen(season, isConnected: NetworkMonitor.shared.isConnected) else { return }
        seasonPage = season
    }

    // MARK: - Series Header

    private var seriesHeaderSection: some View {
        VStack(alignment: .leading, spacing: MobileSpacing.sm) {
            // Series logo / YouTube channel art
            if isYouTubeSeriesStyle {
                // Circular channel art + cleaned title (matches tvOS)
                HStack(spacing: 12) {
                    if let channelArtURL = model.imageURL(item.id, "Primary", maxWidth: ImageSizing.pixelWidth(points: 80)) {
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
                        .accessibilityAddTraits(.isHeader)
                }
            } else {
                DetailLogo(
                    id: item.id, url: model.logoURL(for: item.id), isReported: model.reportsLogo(for: item.id), serverID: serverID, maxSize: CGSize(width: 300, height: 100),
                    title: item.name, font: MobileTypography.scaled(28, weight: .bold), color: MobileColors.textPrimary
                )
            }

            // Metadata + ratings row. Wraps rather than clipping in a narrow
            // split-view column.
            DetailBadgeLine {
                let metaParts = seriesMetadataParts
                if !metaParts.isEmpty {
                    Text(metaParts.joined(separator: " • "))
                }

                DetailRatingsRow(community: model.communityRating, critic: model.criticRating)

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
                    if let channelArtURL = model.imageURL(seriesId, "Primary", maxWidth: ImageSizing.pixelWidth(points: 80)) {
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
            } else if let seriesId = item.seriesId {
                DetailLogo(
                    id: seriesId, url: model.logoURL(for: seriesId), isReported: model.reportsLogo(for: seriesId), serverID: serverID, maxSize: CGSize(width: 250, height: 70),
                    title: item.seriesName ?? "", font: MobileTypography.scaled(20, weight: .semibold), color: MobileColors.textSecondary
                )
            } else if let seriesName = item.seriesName {
                Text(seriesName)
                    .font(MobileTypography.scaled(20, weight: .semibold))
                    .foregroundStyle(MobileColors.textSecondary)
            }

            // Episode title (no S#:E# for YouTube)
            ReadingRow(spacing: 8) {
                if !isYouTubeChannelEpisode, let season = item.parentIndexNumber, let episode = item.indexNumber {
                    Text("S\(season):E\(episode)")
                        .font(MobileTypography.scaled(22, weight: .bold))
                        .foregroundStyle(MobileColors.textPrimary)
                    if !textSize.isAccessibilitySize {
                        Text("•")
                            .foregroundStyle(MobileColors.textTertiary)
                    }
                }
                Text(item.name)
                    .font(MobileTypography.scaled(22, weight: .bold))
                    .foregroundStyle(MobileColors.textPrimary)
                    .lineLimit(textSize.isAccessibilitySize ? nil : 2)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isYouTubeChannelEpisode ? item.name : SpokenText.episode(item))
            .accessibilityAddTraits(.isHeader)

            // Metadata row
            ReadingRow(spacing: MobileSpacing.sm, large: .wraps) {
                // Movies lead with the release year (right before the runtime);
                // episodes keep their full air date.
                if model.isMovie, let year = item.productionYear {
                    Text(String(year))
                } else if let premiereDateStr = item.premiereDate {
                    Text(formatPremiereDate(premiereDateStr))
                }

                if let runtime = item.runTimeTicks {
                    Text("•").accessibilityHidden(true)
                    Text(DetailText.runtime(runtime))
                }
                if let ends = DetailText.endsAt(item) {
                    Text("•").accessibilityHidden(true)
                    Text(ends)
                        .foregroundStyle(MobileColors.accentText)
                }
            }
            .font(MobileTypography.caption)
            .foregroundStyle(MobileColors.textSecondary)
            .accessibilityElement(children: .combine)

            // Ratings + media info (wraps in a narrow split-view column)
            DetailBadgeLine {
                DetailRatingsRow(community: model.communityRating, critic: model.criticRating)
                DetailMediaBadges(info: model.mediaInfo)
                if let status = SeriesStatus(item: item, seriesStatus: model.seriesStatus) {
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
            DetailLogo(
                id: item.id, url: model.logoURL(for: item.id), isReported: model.reportsLogo(for: item.id), serverID: serverID, maxSize: CGSize(width: 300, height: 100),
                title: item.name, font: MobileTypography.scaled(28, weight: .bold), color: MobileColors.textPrimary
            )

            ReadingRow(spacing: MobileSpacing.sm, large: .wraps) {
                if let dateText = premiereDateLongText {
                    Text(dateText)
                } else if let year = item.productionYear {
                    Text(String(year))
                }

                if let runtime = item.runTimeTicks {
                    Text("•").accessibilityHidden(true)
                    Text(DetailText.runtime(runtime))
                }

                if let ends = DetailText.endsAt(item) {
                    Text("•").accessibilityHidden(true)
                    Text(ends)
                        .foregroundStyle(MobileColors.accentText)
                }
            }
            .font(MobileTypography.caption)
            .foregroundStyle(MobileColors.textSecondary)
            .accessibilityElement(children: .combine)

            DetailBadgeLine {
                DetailRatingsRow(community: model.communityRating, critic: model.criticRating)
                DetailMediaBadges(info: model.mediaInfo)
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

    @ViewBuilder
    private var overviewSection: some View {
        let cleanOverview = DetailText.strippingURLs(item.overview ?? "")
        if !cleanOverview.isEmpty {
            VStack(alignment: .leading, spacing: MobileSpacing.xs) {
                Text(cleanOverview)
                    .font(MobileTypography.body)
                    .foregroundStyle(MobileColors.textSecondary)
                    .lineLimit(DetailText.overviewLines(isExpanded: overviewExpanded, usual: 4, textSize: textSize))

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
            .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in
                // Large text needs more than half of a narrow page.
                textSize.isAccessibilitySize ? max(width * 0.5, min(width - 2 * MobileSpacing.md, 560)) : width * 0.5
            }
        }
    }

    /// Shuffle: play a random episode of this series.
    private func shuffleEpisode() async {
        if let episode = await model.randomEpisodeToPlay() { playingItem = episode }
    }

    // MARK: - Action Buttons

    // The rows wrap in a narrow window, rather than being squeezed.

    private var seriesActionButtons: some View {
        WrappingHStack(spacing: MobileSpacing.md, minLineHeight: buttonLineHeight) {
            let next = model.nextEpisodeToPlay
            let hasProgress = (next?.userData?.playbackPositionTicks ?? 0) > 0
            if model.nextPlay.offersPlay {
                MobilePlayButton(
                    title: MobilePlayButton.title(for: next, isSeries: true, hasProgress: hasProgress),
                    possibleTitles: MobilePlayButton.possibleSeriesTitles
                ) {
                    finishPlayPress(model.playPress.press(model.nextPlay))
                }
            }

            Button {
                Task { await shuffleEpisode() }
            } label: {
                Label("Shuffle", systemImage: "shuffle")
                    .font(MobileTypography.scaled(14, weight: .semibold))
            }
            .buttonStyle(.bordered)

            watchedButton

            if (model.isSeries || !model.episodes.isEmpty) && NetworkMonitor.shared.isOnline && capabilities.downloads {
                BulkDownloadMenu(
                    seasonEpisodes: model.episodes,
                    seasonName: model.selectedSeason?.name,
                    seriesId: model.isSeries ? item.id : nil,
                    serverID: serverID
                )
            }

            if NetworkMonitor.shared.isOnline {
                addToListButton
                moreMenu
            }

            // Last, in the order the page learns of them: they push nothing (#1168).
            if hasTrailer { trailerButton }
            if hasProgress, let next { startOverButton(next) }
        }
    }

    private func finishPlayPress(_ outcome: PlayPress.Outcome<BaseItemDto>) {
        switch outcome {
        case .wait: break
        case .tell(let message): model.errorMessage = message
        case .lookAgain:
            Task {
                await model.lookForNextEpisodeAgain()
                finishPlayPress(model.playPress.settle(model.nextPlay))
            }
        case .play(let episode):
            DetailAmbience.stopForPlayback()
            playingItem = episode
        }
    }

    private var episodeActionButtons: some View {
        WrappingHStack(spacing: MobileSpacing.md, minLineHeight: buttonLineHeight) {
            itemPlayButton

            watchedButton

            if NetworkMonitor.shared.isOnline {
                if capabilities.downloads {
                    DownloadButton(item: item, serverID: serverID, quality: nil, offersBulkOptions: true)
                }
                addToListButton
                moreMenu
            }

            // Last: a row can be behind on what was watched (#1168).
            if model.offersStartOver { startOverButton(item) }
        }
    }

    private var movieActionButtons: some View {
        WrappingHStack(spacing: MobileSpacing.md, minLineHeight: buttonLineHeight) {
            itemPlayButton

            watchedButton

            if NetworkMonitor.shared.isOnline {
                if capabilities.downloads {
                    DownloadButton(item: item, serverID: serverID, quality: nil)
                }
                addToListButton
                moreMenu
            }

            // Last: they come with the full item, and push nothing (#1168).
            if hasTrailer { trailerButton }
            if model.offersStartOver { startOverButton(item) }
        }
    }

    /// Play of a movie or an episode.
    private var itemPlayButton: some View {
        MobilePlayButton(
            title: MobilePlayButton.title(for: item, isSeries: false, hasProgress: model.hasProgress),
            possibleTitles: MobilePlayButton.possibleItemTitles
        ) {
            DetailAmbience.stopForPlayback()
            playingItem = item
        }
    }

    private func startOverButton(_ item: BaseItemDto) -> some View {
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

    private var hasTrailer: Bool { (item.localTrailerCount ?? 0) > 0 }

    private var trailerButton: some View {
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

    /// Play the item's local trailer inline (Trailarr). The button only appears
    /// when a local trailer exists (LocalTrailerCount > 0), matching Roku.
    private func playLocalTrailer() async {
        if let trailer = await model.trailerToPlay() { playingItem = trailer }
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
            Task { await model.toggleWatched() }
        } label: {
            Image(systemName: model.isWatched ? "checkmark.circle.fill" : "checkmark.circle")
                .font(MobileTypography.scaled(20))
                .foregroundStyle(model.isWatched ? MobileColors.accent : MobileColors.textSecondary)
        }
        .buttonStyle(.bordered)
        .tint(.white)
        .accessibilityLabel(model.isWatched ? LocalizedStringKey("Mark as Unwatched") : LocalizedStringKey("Mark Watched"))
    }

    // MARK: - Seasons Section

    private var seasonsSection: some View {
        // lg above the "Episodes" heading, sm below it (to the cards).
        VStack(alignment: .leading, spacing: MobileSpacing.lg) {
            if !model.seasons.isEmpty {
                // Season tabs
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: MobileSpacing.sm) {
                        ForEach(model.seasons) { season in
                            Button {
                                // Tapping the season already shown opens its page (#760).
                                if model.selectedSeason?.id == season.id {
                                    openSeasonPage(season)
                                    return
                                }
                                model.select(season)
                            } label: {
                                Text(season.name)
                                    .font(MobileTypography.scaled(14, weight: model.selectedSeason?.id == season.id ? .bold : .medium))
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background(model.selectedSeason?.id == season.id ? MobileColors.accent : MobileColors.cardBackground)
                                    .foregroundStyle(model.selectedSeason?.id == season.id ? .black : .white)
                                    .clipShape(Capsule())
                            }
                            .accessibilityAddTraits(model.selectedSeason?.id == season.id ? .isSelected : [])
                            .seasonTabMenu(
                                for: season,
                                action: model.seasonWatchAction(for: season),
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
            if model.isLoadingEpisodes {
                LoadingWheel()
                    .frame(maxWidth: .infinity)
                    .frame(height: 150)
            } else if !model.episodes.isEmpty {
                VStack(alignment: .leading, spacing: MobileSpacing.sm) {
                    Text(model.episodesHeading)
                        .font(MobileTypography.headline)
                        .foregroundStyle(MobileColors.textPrimary)
                        .padding(.horizontal, MobileSpacing.md)
                        .accessibilityAddTraits(.isHeader)

                    // Opens on the current episode (next up, or the one this
                    // page is for), as the tvOS and Roku rows do — the row
                    // used to sit at E1 however far into a season you were.
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: MobileSpacing.md) {
                                ForEach(model.episodes) { episode in
                                    MobileEpisodeCard(
                                        episode: episode,
                                        isCurrentEpisode: episode.id == model.currentEpisodeId,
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
                        .onChange(of: model.episodes.map(\.id)) { _, _ in scrollToCurrentEpisode(proxy) }
                        .onChange(of: model.currentEpisodeId) { _, _ in scrollToCurrentEpisode(proxy) }
                    }
                }
            }
        }
    }

    /// Brings the current episode to the front of the row, if it is in the
    /// season being shown (another season's tab shows that season from E1).
    private func scrollToCurrentEpisode(_ proxy: ScrollViewProxy) {
        guard let id = model.currentEpisodeId, model.episodes.contains(where: { $0.id == id }) else { return }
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
                .accessibilityAddTraits(.isHeader)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: MobileSpacing.md) {
                    ForEach(cast) { person in
                        MobileCastCard(person: person, serverID: serverID, opensPerson: capabilities.personFilmography) {
                            // The person page is a filmography, which Plex has no route for.
                            if capabilities.personFilmography { showingPersonDetail = person }
                        }
                    }
                }
                .padding(.horizontal, MobileSpacing.md)
            }
        }
    }

    // MARK: - Formatting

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
    /// Watched offline, for VoiceOver; the caller draws the mark.
    var isWaitingToSync = false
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
                                        .fill(ServerAccent.activeProgressTrack)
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

                    // One text, so that a second line at large sizes starts at the left.
                    Text(detailLine)
                        .font(MobileTypography.scaled(11))
                        .foregroundStyle(MobileColors.textTertiary)
                }
                .frame(width: 180, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .episodeSpokenLabel(
            episode, isYouTube: isYouTube, isCurrent: isCurrentEpisode, serverID: serverID, isWaitingToSync: isWaitingToSync
        )
        .macHoverHighlight()
        .cardTextSize()
    }

    private var detailLine: String {
        [
            isYouTube ? nil : episode.indexNumber.map { String(localized: "E\($0)") },
            shortAirDateText,
            episode.runTimeTicks.map { String(localized: "\(Int($0 / 10_000_000 / 60)) min") }
        ].compactMap { $0 }.joined(separator: " • ")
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
    /// False where person pages don't exist (Plex).
    var opensPerson = true
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    private var imageRequest: ImageRequest? {
        let serverURL = serverID.flatMap { id in
            SessionManager.shared.servers.first(where: { $0.id == id })?.url
        } ?? SessionManager.shared.serverURL
        return SessionManager.shared.screenClient(forServerID: serverID).personImageRequest(
            person, maxWidth: ImageSizing.pixelWidth(points: 70), serverURL: serverURL, serverID: serverID
        )
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: MobileSpacing.xs) {
                if let imageRequest {
                    LazyImage(request: imageRequest) { state in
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
                    .lineLimit(textSize.isAccessibilitySize ? 3 : 1)

                if let role = person.displayRole {
                    Text(role)
                        .font(MobileTypography.scaled(11))
                        .foregroundStyle(MobileColors.textTertiary)
                        .lineLimit(textSize.isAccessibilitySize ? 3 : 1)
                }
            }
            .frame(width: 80)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(person.displayRole.map { "\(person.name), \($0)" } ?? person.name)
        // Where there is no person page, a name to read and nothing to press.
        .accessibilityRemoveTraits(opensPerson ? [] : .isButton)
        .accessibilityHint(opensPerson ? Text("Show other movies and shows with this person") : Text(verbatim: ""))
        .macHoverHighlight()
        .cardTextSize()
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
