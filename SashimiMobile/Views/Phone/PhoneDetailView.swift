import SwiftUI
import UIKit
import NukeUI

// swiftlint:disable file_length type_body_length
// PhoneDetailView handles movies, series, and episodes in one stacked layout - splitting would fragment related display logic

struct PhoneDetailView: View {
    /// "Request Missing Seasons" (Seerr) in the More menu of a show.
    @StateObject private var missingSeasons = SeerrMissingSeasonsOffer()
    /// What the page shows and does; this view only lays it out.
    @StateObject private var model: DetailContentModel
    var libraryName: String?
    var serverID: String?

    // MARK: - What it presents

    @Environment(\.dynamicTypeSize) private var textSize
    @State private var playingItem: BaseItemDto?
    @State private var startOverItem: BaseItemDto?
    /// The highest button's height.
    @ScaledMetric private var buttonLineHeight: CGFloat = 37.5
    @State private var showingEpisodeDetail: BaseItemDto?
    @State private var showingPersonDetail: PersonInfo?
    @State private var pendingServerMedia: ServerMediaResult?
    @State private var selectedServerMedia: ServerMediaResult?
    @State private var showSeriesDetail = false
    @State private var overviewExpanded = false
    // Admin menu (tvOS parity): File Info / Refresh Metadata / Delete
    @State private var showingFileInfo = false
    /// Edit Metadata or Edit Artwork.
    @State private var editRequest: TitleEditRequest?
    @State private var showingDeleteConfirm = false
    @State private var seasonWatchRequest: SeasonWatchRequest?
    /// The season page (#760): Go to Season, or a season tab tapped again.
    @State private var seasonPage: BaseItemDto?
    @State private var channelTarget: ChannelTarget?
    @State private var showingAddToList = false
    @ObservedObject private var session = SessionManager.shared
    /// "Ends at" follows 24-Hour Time.
    @ObservedObject private var playbackSettings = PlaybackSettings.shared
    @StateObject private var dismiss = DismissHolder()
    @ObservedObject private var downloadManager = DownloadManager.shared

    // MARK: - Computed Properties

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

    private var currentTitleKey: String {
        ServerMediaResultGrouping.titleKey(for: item)
    }

    private var originatingPersonServerID: String? {
        serverID ?? SessionManager.shared.activeServerId
    }

    private var isYouTubeStyle: Bool { DetailContentModel.isYouTube(item, libraryName: libraryName) }

    private var isYouTubeSeriesStyle: Bool {
        model.isSeries && isYouTubeStyle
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

    // MARK: - Body

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                backdropSection
                    .clipped()

                VStack(alignment: .leading, spacing: MobileSpacing.md) {
                    titleSection
                    metadataRow
                    actionButtons
                    overviewSection

                    if model.isSeries || model.isEpisode {
                        seasonsSection
                    }

                    if let people = item.people, !people.isEmpty {
                        castSection(people)
                    }

                    Spacer().frame(height: 40)
                }
                .padding(.horizontal, MobileSpacing.md)
                // Over the banner's faded lower part, as the Spotlight's
                // details are (#894). The YouTube channel header keeps its own.
                .padding(.top, isYouTubeSeriesStyle ? MobileSpacing.sm : -PhoneHeroBanner.contentOverlap)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .clipped()
        .readingTextSize()
        .background(MobileColors.background)
        .navigationBarTitleDisplayMode(.inline)
        .themeSong(for: item)
        .holdsDismiss(in: dismiss)
        .fullScreenPlayer(item: $playingItem, serverID: serverID)
        .fullScreenPlayer(item: $startOverItem, serverID: serverID, startFromBeginning: true)
        .finishesPlayPress($model.playPress, when: model.nextPlay, hasMovedOn: isCovered, perform: finishPlayPress)
        .navigationDestination(isPresented: $showSeriesDetail) {
            if let seriesItem = model.series {
                PhoneDetailView(item: seriesItem, libraryName: libraryName, serverID: serverID)
            }
        }
        .navigationDestination(item: $seasonPage) { season in
            MobileSeasonView(season: season, libraryName: libraryName, serverID: serverID, layout: .phone)
        }
        .playerSheet(item: $showingEpisodeDetail) { episode in
            // Full detail view — one consistent episode UI (matches iPad)
            NavigationStack {
                PhoneDetailView(item: episode, libraryName: libraryName, serverID: serverID)
            }
        }
        .playerSheet(item: $showingPersonDetail, onDismiss: presentPendingServerMedia) { person in
            personDetailView(for: person)
        }
        .fullScreenCover(item: $selectedServerMedia) { source in
            NavigationStack {
                ServerScopedMediaDetailView(source: source)
            }
        }
        .sheet(isPresented: $showingAddToList) {
            MobileAddToListSheet(item: item)
                .dismissesOnOutsideTap()
        }
        .sheet(item: $channelTarget) { target in
            MobileAddToChannelSheet(target: target)
                .dismissesOnOutsideTap()
        }
        .seerrMissingSeasons(missingSeasons, item: item)
        .task {
            await model.load()
        }
        .onChange(of: playingItem) { _, newValue in
            if newValue == nil {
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
            let filePath = model.mediaInfo?.path ?? item.path ?? String(localized: "Path not available")
            Text(filePath)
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
            let errorMessage = model.errorMessage ?? ""
            Text(errorMessage)
        }
    }

    @ViewBuilder
    private func personDetailView(for person: PersonInfo) -> some View {
        NavigationStack {
            PersonDetailView(
                person: person,
                excludingItemID: item.id,
                excludingTitleKey: currentTitleKey,
                originatingServerID: originatingPersonServerID,
                onSelectSource: queueServerMedia
            )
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

    /// File Info / Refresh Metadata / Delete — online only.
    @ViewBuilder
    private var adminMenuItems: some View {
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
    }

    /// Single overflow menu per action row: Go to Series / Season and Add to
    /// Channel first (#760), then Favorite and the admin items.
    private var overflowMenu: some View {
        Menu {
            ForEach(menuEntries, id: \.title) { entry in
                Button {
                    open(entry)
                } label: {
                    Label(entry.title, systemImage: entry.systemImage)
                }
            }
            SeerrMissingSeasonsMenuItem(offer: missingSeasons)
            Divider()
            if capabilities.favorites {
                DetailFavoriteMenuItem(model: model)
            }
            adminMenuItems
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(MobileTypography.scaled(16))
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
            Task { showSeriesDetail = await model.loadedSeries(id: seriesId) != nil }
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

    // MARK: - Backdrop Section

    @ViewBuilder
    private var backdropSection: some View {
        if isYouTubeSeriesStyle {
            VStack(spacing: 0) {
                // Banner
                ZStack(alignment: .bottom) {
                    LazyImage(request: imageRequest(for: backdropImageURL(widthPoints: 0))) { state in
                        if let image = state.image {
                            image.resizable().scaledToFill()
                        } else {
                            Rectangle().fill(MobileColors.cardBackground)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: 120)
                    .clipped()

                    LinearGradient(
                        colors: [.clear, MobileColors.background],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 60)
                }

                // Channel avatar overlapping banner
                LazyImage(request: imageRequest(for: channelAvatarURL)) { state in
                    if let image = state.image {
                        image.resizable().scaledToFill()
                    } else {
                        Circle().fill(MobileColors.cardBackground)
                    }
                }
                .frame(width: 72, height: 72)
                .clipShape(Circle())
                .offset(y: -36)
                .padding(.bottom, -24)
            }
        } else {
            PhoneHeroBanner(serverID: serverID, trailerItem: item, isBlurred: !hasRealBackdrop) { width in
                imageRequest(for: backdropImageURL(widthPoints: width))
            }
        }
    }

    private var channelAvatarURL: URL? {
        model.imageURL(item.id, "Primary", maxWidth: ImageSizing.pixelWidth(points: 72))
    }

    /// Channel avatar for a YouTube EPISODE's header — the series' Primary.
    private func seriesAvatarURL(for seriesId: String) -> URL? {
        model.imageURL(seriesId, "Primary", maxWidth: ImageSizing.pixelWidth(points: 28))
    }

    /// `widthPoints` is the picture's drawn width.
    private func backdropImageURL(widthPoints: CGFloat) -> URL? {
        model.heroURL(
            maxWidth: DetailContentModel.phoneHeroWidth(points: widthPoints, isBanner: isYouTubeSeriesStyle),
            isYouTube: isYouTubeStyle
        )
    }

    /// Whether a genuine landscape backdrop exists. When false, `backdropImageURL`
    /// serves the portrait poster as a fallback, which must be blurred so it
    /// doesn't render as a sliced strip. Mirrors the URL's own tag checks.
    private var hasRealBackdrop: Bool {
        // Episodes always resolve to their OWN Primary in backdropImageURL — a
        // 16:9 still (YouTube thumbnail / TV frame grab), never a portrait
        // poster — so the blur fallback must not apply. Without this, YouTube
        // videos (no backdrop/parentBackdrop tags) rendered their thumbnail as
        // a blurred smear in the hero.
        if model.isEpisode, item.imageTags?["Primary"] != nil { return true }
        if item.backdropImageTags?.isEmpty == false { return true }
        if item.seriesId != nil, item.parentBackdropImageTags?.isEmpty == false { return true }
        return false
    }

    // MARK: - Title Section

    @ViewBuilder
    private var titleSection: some View {
        if model.isEpisode {
            if !isYouTubeChannelEpisode, let seriesId = item.seriesId {
                DetailLogo(
                    id: seriesId, url: model.logoURL(for: seriesId), isReported: model.reportsLogo(for: seriesId), serverID: serverID, maxSize: CGSize(width: CGFloat.infinity, height: 56),
                    title: item.seriesName ?? "", font: MobileTypography.caption, color: MobileColors.textSecondary
                )
            } else if isYouTubeChannelEpisode, let seriesId = item.seriesId, let seriesName = item.seriesName {
                // YouTube channels have no Logo image — show the circular
                // channel avatar (series Primary) + name instead, matching the
                // tvOS/Roku episode headers.
                HStack(spacing: 8) {
                    LazyImage(request: imageRequest(for: seriesAvatarURL(for: seriesId))) { state in
                        if let image = state.image {
                            image.resizable().scaledToFill()
                        } else {
                            Circle().fill(MobileColors.cardBackground)
                        }
                    }
                    .frame(width: 28, height: 28)
                    .clipShape(Circle())
                    Text(seriesName.cleanedYouTubeTitle)
                        .font(MobileTypography.caption)
                        .foregroundStyle(MobileColors.textSecondary)
                }
            } else if let seriesName = item.seriesName {
                Text(isYouTubeStyle ? seriesName.cleanedYouTubeTitle : seriesName)
                    .font(MobileTypography.caption)
                    .foregroundStyle(MobileColors.textSecondary)
            }
        }

        if model.isEpisode {
            episodeTitleText
        } else if model.isSeries, !isYouTubeSeriesStyle {
            DetailLogo(
                id: item.id, url: model.logoURL(for: item.id), isReported: model.reportsLogo(for: item.id), serverID: serverID, maxSize: CGSize(width: CGFloat.infinity, height: 70),
                title: item.name, font: MobileTypography.scaled(22, weight: .bold), color: MobileColors.textPrimary
            )
        } else {
            seriesTitleText
        }
    }

    /// tvOS parity: "S1:E2 • Episode Name" inline at title size.
    private var episodeTitleText: some View {
        ReadingRow(spacing: 8) {
            if !isYouTubeChannelEpisode, let season = item.parentIndexNumber, let episode = item.indexNumber {
                Text("S\(season):E\(episode)")
                    .foregroundStyle(MobileColors.textPrimary)
                if !textSize.isAccessibilitySize {
                    Text("•")
                        .foregroundStyle(MobileColors.textTertiary)
                }
            }
            Text(item.name)
                .foregroundStyle(MobileColors.textPrimary)
                .lineLimit(textSize.isAccessibilitySize ? nil : 3)
        }
        .font(MobileTypography.scaled(22, weight: .bold))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isYouTubeChannelEpisode ? item.name : SpokenText.episode(item))
        .accessibilityAddTraits(.isHeader)
    }

    private var seriesTitleText: some View {
        Text(isYouTubeSeriesStyle ? item.name.cleanedYouTubeTitle : item.name)
            .font(MobileTypography.scaled(22, weight: .bold))
            .foregroundStyle(MobileColors.textPrimary)
            .lineLimit(textSize.isAccessibilitySize ? nil : 3)
            .frame(maxWidth: .infinity, alignment: isYouTubeSeriesStyle ? .center : .leading)
            .clipped()
            .accessibilityAddTraits(.isHeader)
    }

    private func imageRequest(for url: URL?) -> ImageRequest? {
        guard let url else { return nil }
        return SashimiImagePipeline.request(url: url, serverID: serverID)
    }

    /// Premiere date "November 8, 2024" (tvOS parity)
    private var premiereDateLongText: String? {
        DateFormatting.formatLongDate(item.premiereDate)
    }

    // MARK: - Metadata Row

    @ViewBuilder
    private var metadataRow: some View {
        // Metadata line: date • runtime, then a blue "Ends at" (tvOS accent)
        if !metadataParts.isEmpty || DetailText.endsAt(item) != nil {
            metadataLine
                .font(MobileTypography.caption)
        }

        // Ratings + media (quality) chips + status: one line when they fit,
        // wrapping on narrow phones (375pt) instead of clipping the badge.
        DetailBadgeLine {
            DetailRatingsRow(community: model.communityRating, critic: model.criticRating)
            if !model.isSeries {
                DetailMediaBadges(info: model.mediaInfo)
            }
            if let status = SeriesStatus(item: item, seriesStatus: model.seriesStatus) {
                SeriesStatusBadge(status: status)
            }
        }

        // Cert chip + genres — movies only (tvOS-style stroked cert chip)
        if model.isMovie {
            ReadingRow(spacing: MobileSpacing.sm) {
                if let rating = item.officialRating {
                    Text(rating)
                        .font(MobileTypography.scaled(11, weight: .bold))
                        .foregroundStyle(MobileColors.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.4), lineWidth: 1))
                }
                if let genres = item.genres, !genres.isEmpty {
                    Text(genres.prefix(3).joined(separator: " \u{2022} "))
                        .font(MobileTypography.caption)
                        .foregroundStyle(MobileColors.textSecondary)
                        .lineLimit(textSize.isAccessibilitySize ? nil : 1)
                }
            }
        }
    }

    /// One text, so a line that is too long goes on below instead of losing
    /// its "Ends at".
    private var metadataLine: Text {
        let line = Text(metadataParts.joined(separator: " \u{2022} ")).foregroundStyle(MobileColors.textSecondary)
        guard let ends = DetailText.endsAt(item) else { return line }
        let dot = Text(metadataParts.isEmpty ? "" : " \u{2022} ").foregroundStyle(MobileColors.textSecondary)
        return line + dot + Text(ends).foregroundStyle(MobileColors.accentText)
    }

    private var metadataParts: [String] {
        var parts: [String] = []
        // Movies lead with the release year (right before the runtime);
        // episodes/others keep their full air date.
        if model.isMovie, let year = item.productionYear {
            parts.append(String(year))
        } else if let dateText = premiereDateLongText {
            parts.append(dateText)
        } else if let year = item.productionYear {
            parts.append(String(year))
        }
        if let runtime = item.runTimeTicks {
            parts.append(DetailText.runtime(runtime))
        }
        return parts
    }

    /// Play the item's local trailer inline (Trailarr). The button only appears
    /// when a local trailer exists (LocalTrailerCount > 0), matching Roku.
    private func playLocalTrailer() async {
        if let trailer = await model.trailerToPlay() { playingItem = trailer }
    }

    /// Shuffle: play a random episode of this series.
    private func shuffleEpisode() async {
        if let episode = await model.randomEpisodeToPlay() { playingItem = episode }
    }

    // MARK: - Action Buttons

    /// Play, Shuffle, Watched, Download, Add to List, More, then Trailer and
    /// Start Over (#760, #1168).
    ///
    /// What doesn't fit goes on a second line, so every button is on screen. A
    /// late one that starts that line moves the page below it, not the buttons.
    /// Only a title of Play that is much longer than expected ("S2024:E123")
    /// can still send a button to the next line.
    private var actionButtons: some View {
        WrappingHStack(spacing: MobileSpacing.sm, minLineHeight: buttonLineHeight) {
            ForEach(mainRowActions, id: \.self) { action in
                actionButton(action)
            }
        }
    }

    /// What Play plays: a series' next episode, otherwise the item.
    private var playItem: BaseItemDto? {
        model.isSeries ? model.nextEpisodeToPlay : item
    }

    private var playHasProgress: Bool {
        model.isSeries ? (model.nextEpisodeToPlay?.userData?.playbackPositionTicks ?? 0) > 0 : model.hasProgress
    }

    private var mainRowActions: [DetailRowAction] {
        DetailRowAction.mainRow(
            for: item.type,
            hasProgress: model.isSeries ? playHasProgress : model.offersStartOver,
            hasTrailer: (item.localTrailerCount ?? 0) > 0,
            supportsDownloads: NetworkMonitor.shared.isOnline && capabilities.downloads,
            // Lists live on the active server only.
            supportsLists: capabilities.lists && NetworkMonitor.shared.isOnline && (serverID == nil || serverID == SessionManager.shared.activeServerId),
            offersPlay: !model.isSeries || model.nextPlay.offersPlay,
            lateButtonsLast: true
        ).filter { $0 != .more || NetworkMonitor.shared.isOnline }
    }

    @ViewBuilder
    private func actionButton(_ action: DetailRowAction) -> some View {
        switch action {
        case .play:
            MobilePlayButton(
                title: MobilePlayButton.title(for: playItem, isSeries: model.isSeries, hasProgress: playHasProgress),
                possibleTitles: model.isSeries ? MobilePlayButton.possibleSeriesTitles : MobilePlayButton.possibleItemTitles
            ) {
                finishPlayPress(model.isSeries ? model.playPress.press(model.nextPlay) : .play(item))
            }
        case .startOver:
            iconButton("arrow.counterclockwise", label: String(localized: "Start Over")) {
                DetailAmbience.stopForPlayback()
                startOverItem = playItem
            }
        case .shuffle:
            iconButton("shuffle", label: String(localized: "Shuffle")) { Task { await shuffleEpisode() } }
        case .trailer:
            iconButton("film", label: String(localized: "Play Trailer")) { Task { await playLocalTrailer() } }
        case .watched:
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
        case .download:
            downloadButton
        case .addToList:
            iconButton("text.badge.plus", label: String(localized: "Add to List")) { showingAddToList = true }
        case .more:
            overflowMenu
        }
    }

    @ViewBuilder
    private var downloadButton: some View {
        if model.isSeries {
            BulkDownloadMenu(
                seasonEpisodes: model.episodes,
                seasonName: model.selectedSeason?.name,
                seriesId: item.id,
                serverID: serverID,
                compact: true
            )
        } else {
            DownloadButton(item: item, serverID: serverID, quality: nil, offersBulkOptions: model.isEpisode)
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

    private func iconButton(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(MobileTypography.scaled(16))
        }
        .buttonStyle(.bordered)
        .tint(.white)
        .accessibilityLabel(label)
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
                    .lineLimit(DetailText.overviewLines(isExpanded: overviewExpanded, usual: 2, textSize: textSize))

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
        }
    }

    // MARK: - Seasons Section

    private var seasonsSection: some View {
        VStack(alignment: .leading, spacing: MobileSpacing.md) {
            if !model.seasons.isEmpty {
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
                }
            }

            if model.isLoadingEpisodes {
                LoadingWheel()
                    .frame(maxWidth: .infinity)
                    .frame(height: 150)
            } else if !model.episodes.isEmpty {
                VStack(alignment: .leading, spacing: MobileSpacing.sm) {
                    Text(model.episodesHeading)
                        .font(MobileTypography.headline)
                        .foregroundStyle(MobileColors.textPrimary)
                        .accessibilityAddTraits(.isHeader)

                    episodeList
                }
            }
        }
    }

    // MARK: - Episode List (Vertical)

    private var episodeList: some View {
        LazyVStack(spacing: MobileSpacing.sm) {
            ForEach(model.episodes) { episode in
                PhoneEpisodeRow(
                    episode: episode,
                    isCurrentEpisode: episode.id == model.currentEpisodeId,
                    isYouTube: isYouTubeStyle,
                    serverID: serverID
                ) {
                    showingEpisodeDetail = episode
                }
            }
        }
    }

    // MARK: - Cast Section

    private func castSection(_ people: [PersonInfo]) -> some View {
        let cast = PersonInfo.sortedForDisplay(people, limit: 20)

        return VStack(alignment: .leading, spacing: MobileSpacing.sm) {
            Text("Cast & Crew")
                .font(MobileTypography.headline)
                .foregroundStyle(MobileColors.textPrimary)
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
            }
        }
    }
}

// MARK: - Adaptive Detail View (routes iPhone vs iPad)

enum AdaptiveDetailLayout: Equatable {
    case phone
    case pad

    static func forDevice(idiom: UIUserInterfaceIdiom) -> Self {
        MobileLayoutIdiom.usesPadLayout(idiom) ? .pad : .phone
    }
}

/// How tapping an episode card opens that episode (#781). On the Mac and
/// iPad it pushes the episode's own page (back returns to the show); a small
/// sheet there read as a dialog, and Play in it played inside the dialog.
/// iPhone keeps its near-full-height episode sheet.
enum EpisodeOpenStyle: Equatable {
    case push
    case sheet

    static func forDevice(idiom: UIUserInterfaceIdiom) -> Self {
        AdaptiveDetailLayout.forDevice(idiom: idiom) == .pad ? .push : .sheet
    }

    @MainActor static var current: Self {
        forDevice(idiom: UIDevice.current.userInterfaceIdiom)
    }
}

struct AdaptiveDetailView: View {
    let item: BaseItemDto
    var libraryName: String?
    // Keep the existing adaptive entry point compatible with unscoped detail views.
    // swiftlint:disable:next implicit_optional_initialization
    var serverID: String? = nil
    // swiftlint:disable:next implicit_optional_initialization
    var initialSeasonID: String? = nil
    private let deviceIdiom: UIUserInterfaceIdiom?

    init(
        item: BaseItemDto,
        libraryName: String? = nil,
        serverID: String? = nil,
        initialSeasonID: String? = nil,
        deviceIdiom: UIUserInterfaceIdiom? = nil
    ) {
        self.item = item
        self.libraryName = libraryName
        self.serverID = serverID
        self.initialSeasonID = initialSeasonID
        self.deviceIdiom = deviceIdiom
    }

    // A phone's horizontal size class changes when it rotates, but its device
    // idiom does not. Keep the detail view type stable so a presented player's
    // fullScreenCover state survives portrait/landscape changes.
    private var layout: AdaptiveDetailLayout {
        AdaptiveDetailLayout.forDevice(idiom: deviceIdiom ?? UIDevice.current.userInterfaceIdiom)
    }

    private var detailContent: AdaptiveDetailContent {
        if let containerContent { return containerContent }
        // A season has its own page (#760) on every device.
        if item.type == .season {
            return .season(MobileSeasonView(season: item, libraryName: libraryName, serverID: serverID, layout: layout))
        }
        switch layout {
        case .phone:
            return .phone(
                PhoneDetailView(
                    item: item,
                    libraryName: libraryName,
                    serverID: serverID,
                    initialSeasonID: initialSeasonID
                )
            )
        case .pad:
            return .pad(
                MobileDetailView(
                    item: item,
                    libraryName: libraryName,
                    serverID: serverID,
                    initialSeasonID: initialSeasonID
                )
            )
        }
    }

    var body: some View {
        detailContent
    }

    private var containerContent: AdaptiveDetailContent? {
        switch ContainerPage.page(for: item, serverID: serverID) {
        case .title: return nil
        case .list(let list): return .list(MobileListDetailView(list: list))
        case .contents: return .contents(MobileContainerView(item: item, serverID: serverID))
        }
    }
}

enum AdaptiveDetailContent: View {
    case phone(PhoneDetailView)
    case pad(MobileDetailView)
    case season(MobileSeasonView)
    case list(MobileListDetailView)
    case contents(MobileContainerView)

    /// Nil: the page is the same on every device.
    var layout: AdaptiveDetailLayout? {
        switch self {
        case .phone:
            return .phone
        case .pad:
            return .pad
        case .season(let view):
            return view.layout
        case .list, .contents:
            return nil
        }
    }

    @ViewBuilder
    var body: some View {
        switch self {
        case .phone(let view):
            view
        case .pad(let view):
            view
        case .season(let view):
            view
        case .list(let view):
            view
        case .contents(let view):
            view
        }
    }
}
