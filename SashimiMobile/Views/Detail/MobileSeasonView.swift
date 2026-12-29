import SwiftUI

/// One season of a show (#760) on iPhone, iPad and Mac: poster, the show's
/// name, "Season N · X episodes · Y of X watched", Play for the next
/// unwatched episode, the season-wide watched mark, Download Season, Series,
/// and the season's episodes in the series page's card style, under the
/// series' backdrop and hero trailer (#764).
struct MobileSeasonView: View {
    var libraryName: String?
    var serverID: String?
    let layout: AdaptiveDetailLayout

    @StateObject private var model: SeasonDetailViewModel
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var playingItem: BaseItemDto?
    @State private var startOverItem: BaseItemDto?
    @State private var playPress = PlayPress()
    @State private var showingEpisode: BaseItemDto?
    /// An episode card on the Mac and iPad pushes the episode's page (#781).
    @State private var episodePage: BaseItemDto?
    @State private var seasonWatchRequest: SeasonWatchRequest?
    @State private var editRequest: TitleEditRequest?
    @State private var errorMessage: String?

    init(season: BaseItemDto, libraryName: String? = nil, serverID: String? = nil, layout: AdaptiveDetailLayout) {
        self.libraryName = libraryName
        self.serverID = serverID
        self.layout = layout
        _model = StateObject(wrappedValue: SeasonDetailViewModel(season: season, serverID: serverID))
    }

    private var isYouTube: Bool { DetailContentModel.isYouTube(model.season, libraryName: libraryName) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // iPhone: the series' backdrop and trailer across the top, as
                // on the series page.
                if layout == .phone {
                    PhoneHeroBanner(serverID: serverID, trailerItem: model.season) { width in
                        heroURL(maxWidth: DetailContentModel.phoneHeroWidth(points: width, isBanner: isYouTube))
                            .map { SashimiImagePipeline.request(url: $0, serverID: serverID) }
                    }
                    .clipped()
                }
                VStack(alignment: .leading, spacing: MobileSpacing.xl) {
                    header
                    episodesSection
                }
                .padding(MobileSpacing.md)
                // iPhone: over the banner's faded lower part (#894).
                .padding(.top, layout == .phone ? -PhoneHeroBanner.contentOverlap : 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .clipped()
        .padSpotlightContentInsetOnPad(layout == .pad)
        .readingTextSize()
        // iPad and Mac: the series' backdrop and trailer top-right, fading
        // into the page, as on the series page (#764).
        .background {
            if layout == .pad {
                PadDetailHeroBackground(serverID: serverID, trailerItem: model.season) { maxWidth in
                    heroURL(maxWidth: maxWidth)
                }
            } else {
                MobileColors.background
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .themeSong(for: model.season)
        .fullScreenPlayer(item: $playingItem, serverID: serverID)
        .fullScreenPlayer(item: $startOverItem, serverID: serverID, startFromBeginning: true)
        .finishesPlayPress(
            $playPress,
            when: model.playChoice,
            hasMovedOn: playingItem != nil || startOverItem != nil || showingEpisode != nil || seasonWatchRequest != nil
                || editRequest != nil,
            perform: finishPlayPress
        )
        .playerSheet(item: $showingEpisode) { episode in
            NavigationStack {
                AdaptiveDetailView(item: episode, libraryName: libraryName, serverID: serverID)
            }
        }
        .navigationDestination(item: $episodePage) { episode in
            AdaptiveDetailView(item: episode, libraryName: libraryName, serverID: serverID)
        }
        .seasonWatchConfirmation($seasonWatchRequest) { request in
            Task {
                if !(await model.applySeasonWatch(request.action)) {
                    errorMessage = SeasonWatchAction.failureMessage
                }
            }
        }
        .titleEditor($editRequest)
        .alert("Error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .task { await model.load() }
        // Posted once the player's stopped report is in: the next episode
        // (and its checkmark) has moved on.
        .onReceive(NotificationCenter.default.publisher(for: .playbackDidStop)) { _ in
            Task { await model.load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sashimiPlayedStateDidChange)) { note in
            guard let change = PlayedStateChange.from(note) else { return }
            Task { await model.apply(change) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sashimiTitleDidChange)) { note in
            guard let id = note.object as? String else { return }
            Task { await model.titleDidChange(id: id) }
        }
    }

    private func openEpisode(_ episode: BaseItemDto) {
        switch EpisodeOpenStyle.current {
        case .push: episodePage = episode
        case .sheet: showingEpisode = episode
        }
    }

    /// The series' backdrop (a YouTube channel's banner): seasons have none.
    private func heroURL(maxWidth: Int) -> URL? {
        DetailContentModel.heroURL(
            for: model.season,
            maxWidth: maxWidth,
            isYouTubeSeries: isYouTube,
            serverID: serverID,
            client: SessionManager.shared.screenClient(forServerID: serverID)
        )
    }

    // MARK: - Header

    /// The Spotlight layout (#894): the details over the backdrop's faded
    /// part, no poster beside them.
    private var header: some View {
        VStack(alignment: .leading, spacing: MobileSpacing.md) {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: MobileSpacing.xs) {
                    Text(isYouTube ? model.title.cleanedYouTubeTitle : model.title)
                        .font(MobileTypography.scaled(layout == .pad ? 28 : 22, weight: .bold))
                        .foregroundStyle(MobileColors.textPrimary)
                        .lineLimit(textSize.isAccessibilitySize ? nil : 3)
                        .accessibilityAddTraits(.isHeader)
                    Text(model.subtitle)
                        .font(MobileTypography.caption)
                        .foregroundStyle(MobileColors.textSecondary)
                    infoRow
                    // iPad and Mac have the width for the buttons beside the details.
                    if layout == .pad {
                        actionRow
                            .padding(.top, MobileSpacing.xs)
                    }
                }
            }
            if layout == .phone {
                actionRow
            }
        }
    }

    private var infoRow: some View {
        DetailBadgeLine {
            if let year = model.season.productionYear {
                Text(String(year))
                    .font(MobileTypography.caption)
                    .foregroundStyle(MobileColors.textSecondary)
            }
            if let rating = model.officialRating {
                Text(rating)
                    .font(MobileTypography.scaled(11, weight: .bold))
                    .foregroundStyle(MobileColors.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.4), lineWidth: 1))
            }
            if let status = model.status {
                SeriesStatusBadge(status: status)
            }
        }
    }

    /// Wraps onto a second line when it doesn't fit (a phone) rather than
    /// hiding Download Season and Series off the edge.
    ///
    /// Every button is there from the start and stays: one that can't be used
    /// yet, or at all, is disabled in its place, so none moves under a finger
    /// (#1168).
    ///
    /// Tighter on a phone, so that Play and Mark Season Watched share a line
    /// from 390 points up, in English at the normal text size.
    private var actionRow: some View {
        WrappingHStack(spacing: layout == .phone ? MobileSpacing.xs : MobileSpacing.sm) {
            MobilePlayButton(
                title: model.playChoice.title,
                possibleTitles: MobilePlayButton.possibleSeasonTitles(number: model.season.indexNumber),
                isTight: layout == .phone
            ) {
                finishPlayPress(playPress.press(model.playChoice))
            }
            .disabled(!model.playChoice.offersPlay)

            let action = model.watchAction
            Button {
                seasonWatchRequest = SeasonWatchRequest(season: model.season, action: action)
            } label: {
                Label(action.title, systemImage: action == .markWatched ? "checkmark.circle" : "checkmark.circle.fill")
                    .font(MobileTypography.scaled(14, weight: .semibold))
                    .wholeUntilLargeText()
                    .padding(.horizontal, layout == .phone ? -MobilePlayButton.tightening : 0)
            }
            .buttonStyle(.bordered)
            .tint(.white)
            // It needs only the season, not its episodes: a failed load leaves it usable.
            .disabled(
                !model.hasLoaded || (model.episodes.isEmpty && !model.loadFailed)
                    || !SeasonWatchAction.canApply(to: model.season, isConnected: NetworkMonitor.shared.isConnected)
            )

            if SessionManager.shared.capabilities(forServerID: serverID).downloads {
                BulkDownloadMenu(
                    seasonEpisodes: model.episodes,
                    seasonName: model.season.name,
                    serverID: serverID,
                    title: String(localized: "Download Season")
                )
                .disabled(model.episodes.isEmpty || !NetworkMonitor.shared.isOnline)
            }

            seriesLink

            // Last: it may only turn up once the server has said who is one.
            if SessionManager.shared.itemServerActions(for: model.season, serverID: serverID).edit {
                moreMenu
            }
        }
    }

    /// For administrators.
    private var moreMenu: some View {
        Menu {
            TitleEditMenuItems(item: model.season, serverID: serverID) { editRequest = $0 }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(MobileTypography.scaled(20))
                .foregroundStyle(MobileColors.textSecondary)
        }
        .buttonStyle(.bordered)
        .tint(.white)
        .accessibilityLabel("More")
    }

    /// A link rather than a navigationDestination: this page is itself
    /// pushed, and a destination declared on a pushed page never fired.
    private var seriesLink: some View {
        NavigationLink {
            if let series = model.series {
                AdaptiveDetailView(item: series, libraryName: libraryName, serverID: serverID)
            }
        } label: {
            Label("Series", systemImage: "tv")
                .font(MobileTypography.scaled(14, weight: .semibold))
                .wholeUntilLargeText()
        }
        .buttonStyle(.bordered)
        .tint(.white)
        .disabled(model.series == nil)
    }

    private func finishPlayPress(_ outcome: PlayPress.Outcome<SeasonPlayTarget>) {
        switch outcome {
        case .wait: break
        case .tell(let message): errorMessage = message
        case .lookAgain:
            Task {
                await model.load()
                finishPlayPress(playPress.settle(model.playChoice))
            }
        case .play(let target):
            DetailAmbience.stopForPlayback()
            if target.startsOver {
                startOverItem = target.episode
            } else {
                playingItem = target.episode
            }
        }
    }

    // MARK: - Episodes

    @ViewBuilder
    private var episodesSection: some View {
        VStack(alignment: .leading, spacing: MobileSpacing.sm) {
            Text("Episodes")
                .font(MobileTypography.headline)
                .foregroundStyle(MobileColors.textPrimary)
                .accessibilityAddTraits(.isHeader)

            if model.isLoading && !model.hasLoaded {
                LoadingWheel()
                    .frame(maxWidth: .infinity)
                    .frame(height: 150)
            } else if model.episodes.isEmpty {
                Text(model.loadFailed ? LocalizedStringKey("Couldn't load this season's episodes.") : LocalizedStringKey("This season has no episodes."))
                    .font(MobileTypography.body)
                    .foregroundStyle(MobileColors.textSecondary)
            } else if layout == .pad {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 180), spacing: MobileSpacing.md, alignment: .top)],
                    alignment: .leading,
                    spacing: MobileSpacing.lg
                ) {
                    ForEach(model.episodes) { episode in
                        MobileEpisodeCard(
                            episode: episode,
                            isCurrentEpisode: episode.id == model.playTarget?.episode.id,
                            isYouTube: isYouTube,
                            serverID: serverID
                        ) {
                            openEpisode(episode)
                        }
                        .contextMenu {
                            // The episode download menu (#744); acts on the active server.
                            if serverID == nil { ItemContextMenu(item: episode) }
                        }
                    }
                }
            } else {
                LazyVStack(spacing: MobileSpacing.sm) {
                    ForEach(model.episodes) { episode in
                        PhoneEpisodeRow(
                            episode: episode,
                            isCurrentEpisode: episode.id == model.playTarget?.episode.id,
                            isYouTube: isYouTube,
                            serverID: serverID
                        ) {
                            openEpisode(episode)
                        }
                    }
                }
            }
        }
    }
}
