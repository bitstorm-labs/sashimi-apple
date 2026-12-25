import SwiftUI

/// One season of a show (#760): the show's name, "Season N · X
/// episodes · Y of X watched", Play for the next unwatched episode, the
/// season-wide watched mark, Series, and the season's episodes, over the
/// series' backdrop and hero trailer (#764).
struct SeasonDetailView: View {
    let serverID: String?
    var forceYouTubeStyle = false

    @StateObject private var model: SeasonDetailViewModel
    @State private var playingItem: BaseItemDto?
    @State private var startFromBeginning = false
    @State private var showingEpisode: BaseItemDto?
    @State private var showingSeries: BaseItemDto?
    @State private var seasonWatchRequest: SeasonWatchRequest?
    @State private var playPress = PlayPress()
    @FocusState private var rowFocus: RowButton?

    private enum RowButton { case play, watched, series }

    init(season: BaseItemDto, serverID: String?, forceYouTubeStyle: Bool = false) {
        self.serverID = serverID
        self.forceYouTubeStyle = forceYouTubeStyle
        _model = StateObject(wrappedValue: SeasonDetailViewModel(season: season, serverID: serverID))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                header
                    .padding(.horizontal, 60)
                    .focusSection()
                episodesSection
                    .focusSection()
            }
            .padding(.vertical, 60)
        }
        // The series' backdrop and hero trailer, exactly as on the series
        // page: seasons have neither of their own (#764).
        .background {
            DetailHeroBackground(
                image: DetailHero.tvImage(for: model.season, isYouTubeSeries: forceYouTubeStyle),
                isYouTubeSeries: forceYouTubeStyle,
                tagSource: model.season,
                trailerItem: model.season,
                serverID: serverID
            )
        }
        .themeSong(for: model.season)
        // A full-screen cover: the app root's toasts draw under it (#875).
        .toastOverlay()
        .fullScreenCover(item: $playingItem) { episode in
            PlayerView(item: episode, serverID: serverID, startFromBeginning: startFromBeginning)
        }
        .fullScreenCover(item: $showingEpisode) { episode in
            MediaDetailView(item: episode, forceYouTubeStyle: forceYouTubeStyle, serverID: serverID)
        }
        .fullScreenCover(item: $showingSeries) { series in
            MediaDetailView(item: series, forceYouTubeStyle: forceYouTubeStyle, serverID: serverID)
        }
        .seasonWatchConfirmation($seasonWatchRequest) { request in
            Task {
                if await model.applySeasonWatch(request.action) {
                    ToastManager.shared.show(request.action.successMessage, type: .success)
                } else {
                    ToastManager.shared.show(SeasonWatchAction.failureMessage)
                }
            }
        }
        .task { await model.load() }
        // Whoever has moved off Play is no longer waiting for it.
        .finishesPlayPress($playPress, when: model.playChoice, hasMovedOn: rowFocus != .play, perform: finishPlayPress)
        .onChange(of: model.playChoice) { _, choice in
            // Nothing to play: Play goes once the focus is on the next button.
            if !choice.offersPlay, rowFocus == .play {
                rowFocus = showsWatched ? .watched : .series
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .playbackDidEnd)) { _ in
            Task { await model.load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sashimiPlayedStateDidChange)) { note in
            guard let change = PlayedStateChange.from(note) else { return }
            Task { await model.apply(change) }
        }
    }

    // MARK: - Header

    /// The Spotlight layout (#894): the details on the backdrop's dark side,
    /// no poster beside them.
    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 16) {
                Text(forceYouTubeStyle ? model.title.cleanedYouTubeTitle : model.title)
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(SashimiTheme.textPrimary)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)

                Text(model.subtitle)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(SashimiTheme.textSecondary)

                infoRow
            }
            .frame(maxWidth: MediaDetailView.headerWidth, alignment: .leading)

            actionRow
                .padding(.top, 20)
        }
    }

    private var infoRow: some View {
        HStack(spacing: 16) {
            if let year = model.season.productionYear {
                Text(String(year))
                    .font(.subheadline)
                    .foregroundStyle(SashimiTheme.textSecondary)
            }
            if let rating = model.officialRating {
                Text(rating)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(SashimiTheme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(SashimiTheme.textSecondary, lineWidth: 1.5)
                    )
            }
            if let status = model.status {
                SeriesStatusBadge(status: status, fontSize: 18)
            }
        }
    }

    private var actionRow: some View {
        HStack(spacing: 30) {
            if model.playChoice.offersPlay || rowFocus == .play {
                ActionButton(
                    title: model.playChoice.title,
                    icon: "play.fill",
                    isPrimary: true,
                    expectedTitle: model.playChoice == .finding ? String(localized: "Play S\(1)\u{00B7}E\(1)") : nil
                ) {
                    finishPlayPress(playPress.press(model.playChoice))
                }
                .focused($rowFocus, equals: .play)
            }

            if showsWatched {
                let action = model.watchAction
                ActionButton(
                    title: action.title,
                    icon: action == .markWatched ? "checkmark.circle" : "checkmark.circle.fill",
                    isActive: action == .markUnwatched
                ) {
                    seasonWatchRequest = SeasonWatchRequest(season: model.season, action: action)
                }
                .focused($rowFocus, equals: .watched)
            }

            if let series = model.series {
                ActionButton(title: String(localized: "Series"), icon: "tv", isPrimary: false) {
                    showingSeries = series
                }
                .focused($rowFocus, equals: .series)
            }

            Spacer()
        }
    }

    private var showsWatched: Bool {
        model.hasLoaded && SeasonWatchAction.canApply(to: model.season, isConnected: NetworkMonitor.shared.isConnected)
    }

    private func finishPlayPress(_ outcome: PlayPress.Outcome<SeasonPlayTarget>) {
        switch outcome {
        case .wait: break
        case .tell(let message): ToastManager.shared.show(message)
        case .lookAgain:
            Task {
                await model.load()
                finishPlayPress(playPress.settle(model.playChoice))
            }
        case .play(let target):
            startFromBeginning = target.startsOver
            DetailAmbience.stopForPlayback()
            playingItem = target.episode
        }
    }

    // MARK: - Episodes

    @ViewBuilder
    private var episodesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Episodes")
                .font(.headline)
                .foregroundStyle(SashimiTheme.textPrimary)
                .padding(.horizontal, 60)
                .accessibilityAddTraits(.isHeader)

            if model.isLoading && !model.hasLoaded {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .frame(height: 220)
            } else if model.episodes.isEmpty {
                EmptyStateView(
                    icon: "tv",
                    title: model.loadFailed ? String(localized: "Couldn't Load Episodes") : String(localized: "No Episodes"),
                    message: model.loadFailed ? String(localized: "Check the connection and try again") : String(localized: "This season has no episodes")
                )
                .frame(maxWidth: .infinity)
                .frame(height: 220)
            } else {
                episodeStrip
            }
        }
    }

    private var episodeStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                // Lazy, as on the series page: a long season otherwise fires
                // every card's image request at once.
                LazyHStack(spacing: 30) {
                    ForEach(model.episodes) { episode in
                        EpisodeCard(
                            episode: episode,
                            isCurrentEpisode: episode.id == model.playTarget?.episode.id,
                            showEpisodeThumbnail: true,
                            isYouTube: EpisodeCard.showsYouTubeStyle(forced: forceYouTubeStyle, episode: episode)
                        ) {
                            showingEpisode = episode
                        }
                        .id(episode.id)
                    }
                }
                .padding(.horizontal, 60)
                .padding(.vertical, 20)
            }
            .onAppear { scrollToPlayTarget(proxy) }
        }
    }

    private func scrollToPlayTarget(_ proxy: ScrollViewProxy) {
        guard let id = model.playTarget?.episode.id else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            withAnimation { proxy.scrollTo(id, anchor: .leading) }
        }
    }
}
