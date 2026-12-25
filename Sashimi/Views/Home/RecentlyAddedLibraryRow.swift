import SwiftUI

// MARK: - Recently Added Library Row
struct RecentlyAddedLibraryRow: View {
    let library: JellyfinLibrary
    /// Home's `contentRevision`. The row loads its own items, so it reloads
    /// when Home does (back from the player, the timer, a watched mark);
    /// it used to load once and keep stale "N new" badges and checkmarks.
    var refreshToken = 0
    let onSelect: (BaseItemDto) -> Void
    @State private var items: [BaseItemDto] = []
    @State private var episodeCounts: [String: Int] = [:]  // seriesId -> count of new episodes
    @State private var newestEpisodes: [String: BaseItemDto] = [:]  // channelId -> newest video
    @State private var isLoading = true
    @State private var loadError = false

    private var sectionTitle: String {
        String(localized: "Recently Added \(library.name)").cleanedYouTubeTitle
    }

    // Detect YouTube library by name
    private var isYouTubeLibrary: Bool {
        library.name.lowercased().contains("youtube")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(sectionTitle)
                .font(.system(size: 40, weight: .bold))
                .foregroundStyle(SashimiTheme.textPrimary)
                .padding(.horizontal, 40)
                .accessibilityAddTraits(.isHeader)

            if isLoading {
                HStack {
                    Spacer()
                    ProgressView()
                        .tint(SashimiTheme.accent)
                    Spacer()
                }
                .frame(height: isYouTubeLibrary ? 260 : 340)
            } else if loadError {
                HStack {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.largeTitle)
                            .foregroundStyle(SashimiTheme.textTertiary)
                        Text("Failed to load")
                            .font(.headline)
                            .foregroundStyle(SashimiTheme.textSecondary)
                        Button("Retry") {
                            Task { await loadItems() }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(SashimiTheme.accentText)
                        .homeCard("retry")
                    }
                    Spacer()
                }
                .frame(height: isYouTubeLibrary ? 260 : 340)
            } else if items.isEmpty {
                HStack {
                    Spacer()
                    Text("No items")
                        .font(.headline)
                        .foregroundStyle(SashimiTheme.textTertiary)
                    Spacer()
                }
                .frame(height: isYouTubeLibrary ? 260 : 340)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: isYouTubeLibrary ? 24 : 40) {
                        ForEach(items) { item in
                            let key = item.seriesId ?? item.id
                            // Use actual unplayed count from series (nil means no unwatched or not a series)
                            let unplayedCount = episodeCounts[key]
                            MediaPosterButton(
                                item: item,
                                libraryType: library.collectionType,
                                libraryName: library.name,
                                isCircular: isYouTubeLibrary,
                                badgeCount: (unplayedCount ?? 0) >= 1 ? unplayedCount : nil
                            ) {
                                // The row lists channels (so one prolific uploader
                                // can't crowd the others out), but opening a channel
                                // page isn't what you want from "Recently Added" —
                                // jump to the video that put it here. Falls back to
                                // the channel if the prefetch hasn't landed.
                                onSelect(newestEpisodes[item.id] ?? item)
                            }
                        }
                    }
                    .padding(.horizontal, 40)
                    .padding(.vertical, 20)
                }
            }
        }
        .task(id: refreshToken) {
            await loadItems()
        }
    }

    private func loadItems() async {
        isLoading = items.isEmpty  // Only show loading on first load
        loadError = false

        do {
            let isTVLibrary = library.collectionType?.lowercased() == "tvshows"
            let fetchLimit = 30

            let latestItems = try await SessionManager.shared.currentClient.getLatestMedia(
                parentId: library.id,
                limit: fetchLimit,
                includeWatched: true,
                collectionType: library.collectionType
            )
            let dedupedItems = deduplicateBySeries(latestItems)
            items = dedupedItems

            // Fetch actual unplayed counts from series (for TV shows)
            if isTVLibrary {
                await loadUnplayedCounts(for: dedupedItems)
            }
            if isYouTubeLibrary {
                await loadNewestEpisodes(for: dedupedItems)
            }
        } catch is CancellationError {
            // Ignore cancellation errors - expected during navigation
        } catch {
            loadError = true
        }

        isLoading = false
    }

    private func loadUnplayedCounts(for items: [BaseItemDto]) async {
        episodeCounts = await RecentlyAddedCounts.unplayedCounts(
            for: items, client: SessionManager.shared.currentClient)
    }

    /// Resolve each channel's most recently added video, so selecting a card in a
    /// YouTube row opens that video rather than the channel page. Prefetched
    /// concurrently while the row renders, so the press itself never waits on a
    /// round-trip.
    private func loadNewestEpisodes(for items: [BaseItemDto]) async {
        let channelIds = items.compactMap { $0.type == .series ? $0.id : nil }

        let fetched = await withTaskGroup(of: (String, BaseItemDto)?.self) { group in
            for channelId in channelIds {
                group.addTask {
                    do {
                        let response = try await SessionManager.shared.currentClient.getItems(
                            parentId: channelId,
                            includeTypes: [.episode],
                            sortBy: "DateCreated",
                            sortOrder: "Descending",
                            limit: 1
                        )
                        guard let newest = response.items.first else { return nil }
                        return (channelId, newest)
                    } catch {
                        // A channel that fails to resolve just falls back to
                        // opening the channel page.
                        return nil
                    }
                }
            }
            var out: [String: BaseItemDto] = [:]
            for await result in group {
                if let (channelId, episode) = result { out[channelId] = episode }
            }
            return out
        }

        newestEpisodes = fetched
    }

    private func deduplicateBySeries(_ items: [BaseItemDto]) -> [BaseItemDto] {
        var seen = Set<String>()
        var result: [BaseItemDto] = []

        for item in items {
            // Group episodes and videos by their series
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

/// The "N new" badges of a Recently Added row: each series' unwatched
/// episode count.
enum RecentlyAddedCounts {
    /// Series id -> unwatched episodes, for the series among `items` (an
    /// episode or video counts for its series). Series with none are left out.
    static func unplayedCounts(for items: [BaseItemDto], client: any MediaLibraryClient) async -> [String: Int] {
        // Collect unique series IDs (handles both regular TV episodes and YouTube videos)
        let seriesIds = Set(items.compactMap { item -> String? in
            if item.type == .episode { return item.seriesId }
            if item.type == .video { return item.seriesId }
            if item.type == .series { return item.id }
            return nil
        })

        guard !seriesIds.isEmpty else { return [:] }

        // Jellyfin answers every series in one request. One getItem per series
        // was up to 20 requests per TV library each time the row loaded, and
        // the row now reloads with every Home refresh.
        if let jellyfin = client as? JellyfinClient {
            guard let series = try? await jellyfin.getItemsWithUserData(itemIds: seriesIds.sorted()) else { return [:] }
            var counts: [String: Int] = [:]
            for show in series {
                if let unplayed = show.userData?.unplayedItemCount, unplayed > 0 { counts[show.id] = unplayed }
            }
            return counts
        }

        // Other servers have no batch call: fetch each series CONCURRENTLY.
        return await withTaskGroup(of: (String, Int)?.self) { group in
            for seriesId in seriesIds {
                group.addTask {
                    do {
                        let series = try await client.getItem(itemId: seriesId)
                        guard let unplayedCount = series.userData?.unplayedItemCount, unplayedCount > 0 else { return nil }
                        return (seriesId, unplayedCount)
                    } catch {
                        // Ignore errors for individual series
                        return nil
                    }
                }
            }
            var out: [String: Int] = [:]
            for await result in group {
                if let (seriesId, count) = result { out[seriesId] = count }
            }
            return out
        }
    }
}
