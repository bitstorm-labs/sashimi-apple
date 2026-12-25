import SwiftUI

extension MediaDetailView {
    // MARK: - Seasons Section
    var seasonsSection: some View {
        let seriesId = isSeries ? item.id : item.seriesId

        return VStack(alignment: .leading, spacing: 24) {
            if !seasons.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Seasons")
                        .font(.headline)
                        .foregroundStyle(SashimiTheme.textPrimary)
                        .padding(.horizontal, 60)
                        .accessibilityAddTraits(.isHeader)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(seasons) { season in
                                SeasonTab(
                                    season: season,
                                    isSelected: selectedSeason?.id == season.id
                                ) {
                                    // Select pressed on the season already
                                    // shown opens its page (#760).
                                    if selectedSeason?.id == season.id {
                                        openSeasonPage(season)
                                        return
                                    }
                                    selectedSeason = season
                                    if let seriesId = seriesId {
                                        Task { await loadEpisodesForSeason(seriesId: seriesId, season: season) }
                                    }
                                }
                                // Long-press a season tab: Open Season and the
                                // season-wide watched mark.
                                .seasonTabMenu(
                                    for: season,
                                    action: seasonWatchAction(for: season),
                                    request: $seasonWatchRequest
                                ) {
                                    openSeasonPage(season)
                                }
                            }
                        }
                        .padding(.horizontal, 60)
                        .padding(.vertical, 12)
                    }
                }
                .focusSection()
            }

            if isLoadingEpisodes {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .frame(height: 280)
            } else if !episodes.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Episodes")
                        .font(.headline)
                        .foregroundStyle(SashimiTheme.textPrimary)
                        .padding(.horizontal, 60)
                        .accessibilityAddTraits(.isHeader)

                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            // Lazy: a non-lazy HStack instantiates every child
                            // immediately, so a 24-episode season fired 24
                            // concurrent image requests on appear, ~20 of them
                            // off-screen — saturating the queue ahead of the
                            // images actually on screen.
                            LazyHStack(spacing: 30) {
                                ForEach(episodes) { episode in
                                    EpisodeCard(episode: episode, isCurrentEpisode: episode.id == nextEpisodeToPlay?.id, showEpisodeThumbnail: true, isYouTube: EpisodeCard.showsYouTubeStyle(forced: forceYouTubeStyle, episode: episode)) {
                                        showingEpisodeDetail = episode
                                    }
                                    .id("\(episode.id)-\(refreshID)")
                                }
                            }
                            .padding(.horizontal, 60)
                            .padding(.vertical, 20)
                        }
                        .onAppear {
                            if let nextEpId = nextEpisodeToPlay?.id {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                    withAnimation {
                                        proxy.scrollTo("\(nextEpId)-\(refreshID)", anchor: .leading)
                                    }
                                }
                            }
                        }
                    }
                }
                .focusSection()
            } else if selectedSeason != nil {
                // Empty state when season has no episodes
                EmptyStateView(
                    icon: "tv",
                    title: String(localized: "No Episodes"),
                    message: String(localized: "This season has no episodes")
                )
                .frame(maxWidth: .infinity)
                .frame(height: 280)
            }
        }
    }

    // MARK: - Next Up Section (for episode detail view)
    var nextUpSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("More Episodes")
                .font(.headline)
                .foregroundStyle(SashimiTheme.textPrimary)
                .padding(.horizontal, 60)
                .accessibilityAddTraits(.isHeader)

            if isLoadingEpisodes {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .frame(height: 280)
            } else if !episodes.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        // Lazy for the same reason as the season strip above.
                        LazyHStack(spacing: 30) {
                            ForEach(episodes) { episode in
                                EpisodeCard(
                                    episode: episode,
                                    isCurrentEpisode: episode.id == item.id,
                                    showEpisodeThumbnail: true,
                                    isYouTube: EpisodeCard.showsYouTubeStyle(forced: forceYouTubeStyle, episode: episode)
                                ) {
                                    showingEpisodeDetail = episode
                                }
                                .id(episode.id)
                            }
                        }
                        .padding(.leading, 60)
                        .padding(.trailing, 60)
                        .padding(.vertical, 20)
                    }
                    .onAppear {
                        scrollToCurrentEpisode(proxy: proxy)
                    }
                    // By id: a refresh of the same episodes (one marked
                    // watched, say) must not pull the strip back from where
                    // the viewer moved it (#1129).
                    .onChange(of: episodes.map(\.id)) { _, _ in
                        scrollToCurrentEpisode(proxy: proxy)
                    }
                }
            }
        }
    }

    private func scrollToCurrentEpisode(proxy: ScrollViewProxy) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(item.id, anchor: .leading)
            }
        }
    }

    // MARK: - Season watched state

    func seasonWatchAction(for season: BaseItemDto) -> SeasonWatchAction {
        // `episodes` only describes the selected season, and only once loaded.
        let loaded = season.id == selectedSeason?.id && !isLoadingEpisodes ? episodes : nil
        return SeasonWatchAction.resolve(season: season, loadedEpisodes: loaded)
    }

    func applySeasonWatch(_ request: SeasonWatchRequest) async {
        do {
            try await request.action.apply(seasonId: request.season.id, on: serverID, using: client)
        } catch {
            ToastManager.shared.show(SeasonWatchAction.failureMessage)
            return
        }
        ToastManager.shared.show(request.action.successMessage, type: .success)
        await reloadAfterSeasonWatchChange()
    }

    /// Refresh everything a season-wide played change touches, keeping the
    /// user on the season they were looking at (loadSeriesContent would jump
    /// to whichever season now holds Next Up).
    private func reloadAfterSeasonWatchChange() async {
        guard isSeries else { return }
        if let refreshed = try? await client.getItem(itemId: item.id) {
            item = refreshed
            isWatched = refreshed.userData?.played ?? false
            hasProgress = refreshed.progressPercent > 0 && !isWatched
        }
        if let reloaded = try? await client.getSeasons(seriesId: item.id) {
            seasons = reloaded
            selectedSeason = reloaded.first { $0.id == selectedSeason?.id } ?? selectedSeason
        }
        await findNextEpisodeToPlay()
        if let season = selectedSeason {
            await loadEpisodesForSeason(seriesId: item.id, season: season)
        }
        refreshID = UUID()
    }

    func loadEpisodesForSeason(seriesId: String, season: BaseItemDto) async {
        isLoadingEpisodes = true
        switch await SeasonLoad.run(seriesId: seriesId, season: season, client: client, selectedSeasonID: { selectedSeason?.id }) {
        case .loaded(let loaded): episodes = loaded
        case .failed:
            // Cancelled by Back, or by Play loading again: no news.
            if !Task.isCancelled { ToastManager.shared.show(String(localized: "Failed to load episodes")) }
        case .superseded: return // Leave the spinner up for the request still in flight.
        }
        isLoadingEpisodes = false
    }

    func applyPlayedStateChange(_ change: PlayedStateChange) async {
        if change.itemId == item.id {
            isWatched = change.played
            if change.played { hasProgress = false }
        }
        let seasonId = selectedSeason?.id
        guard let fresh = await change.refreshedEpisodes(
            showing: episodes,
            containerIds: [item.id, item.seriesId, item.seasonId],
            seriesId: isSeries ? item.id : item.seriesId,
            seasonId: seasonId,
            client: client
        ), selectedSeason?.id == seasonId else { return }
        episodes = fresh
    }
}

/// How loading a season's episodes ended.
enum SeasonLoad: Equatable {
    case loaded([BaseItemDto])
    case failed
    /// Another season was selected meanwhile, whose own load fills the list.
    /// Two quick tab presses race: if S1 resolves after S2 was selected,
    /// showing it would put S1's episodes under a highlighted S2 tab, and
    /// playing "S2E1" would start S1E1.
    case superseded

    @MainActor
    static func run(
        seriesId: String, season: BaseItemDto, client: any MediaLibraryClient, selectedSeasonID: () -> String?
    ) async -> SeasonLoad {
        let outcome: SeasonLoad
        do {
            outcome = .loaded(try await client.getEpisodes(seriesId: seriesId, seasonId: season.id))
        } catch {
            outcome = .failed
        }
        return selectedSeasonID() == season.id ? outcome : .superseded
    }
}
