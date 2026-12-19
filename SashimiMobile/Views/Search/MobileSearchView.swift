import NukeUI
import SwiftUI

/// Last-10 search queries, persisted to UserDefaults (tvOS/Roku parity).
private enum RecentSearches {
    private static let key = "recentSearches"
    private static let maxCount = 10

    static func load() -> [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func add(_ query: String) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return load() }
        var list = load().filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        list.insert(trimmed, at: 0)
        list = Array(list.prefix(maxCount))
        UserDefaults.standard.set(list, forKey: key)
        return list
    }

    static func clear() -> [String] {
        UserDefaults.standard.removeObject(forKey: key)
        return []
    }
}

/// Whether a settled query goes into Recent Searches: only with results of
/// its own. The results on screen may still be the previous query's (its
/// search not back yet, or returned empty), which saved queries that found
/// nothing.
enum SearchHistoryCommit {
    static func shouldRecord(query: String, currentQuery: String, resultsQuery: String?, hasResults: Bool) -> Bool {
        currentQuery == query && !query.isEmpty && resultsQuery == query && hasResults
    }
}

/// "2024 · Movie" secondary line under each result card.
private func searchResultSubtitle(_ item: BaseItemDto) -> String {
    var parts: [String] = []
    if let year = item.displayYear { parts.append(String(year)) }
    if let type = item.type {
        switch type {
        case .movie: parts.append(String(localized: "Movie"))
        case .series: parts.append(String(localized: "Series"))
        case .episode: parts.append(String(localized: "Episode"))
        case .boxSet: parts.append(String(localized: "Collection"))
        default: break
        }
    }
    return parts.joined(separator: " · ")
}

struct MobileSearchView: View {
    private let initialQuery: String?
    private let onInitialQueryConsumed: (() -> Void)?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var searchText = ""
    @State private var searchResults: [ServerMediaResultGroup] = []
    /// The query `searchResults` answer.
    @State private var resultsQuery: String?
    @State private var isSearching = false
    @State private var selectedGroup: ServerMediaResultGroup?
    @State private var selectedSource: ServerMediaResult?
    @State private var searchServerWarning: String?
    @State private var recentSearches: [String] = RecentSearches.load()
    @State private var searchTask: Task<Void, Never>?
    @State private var isApplyingInitialQuery = false
    // Only commit a query to history after the user pauses typing on a query
    // that returned results (avoids logging every keystroke prefix).
    @State private var historyTask: Task<Void, Never>?
    /// Titles that aren't on the server, from Seerr (only with an account).
    @StateObject private var seerr = SeerrSearchModel()
    @State private var seerrTarget: SeerrTarget?

    /// The iPad header bar's search field when it drives this view. `nil`
    /// (iPhone) keeps the query private and uses the system `.searchable`
    /// field in the navigation bar.
    private let externalQuery: Binding<String>?
    /// Bumped by the owner of `externalQuery` when Return is pressed in its
    /// field: search now instead of waiting out the typing debounce.
    private let submitCount: Int

    init(
        initialQuery: String? = nil,
        onInitialQueryConsumed: (() -> Void)? = nil,
        query externalQuery: Binding<String>? = nil,
        submitCount: Int = 0
    ) {
        self.initialQuery = initialQuery
        self.onInitialQueryConsumed = onInitialQueryConsumed
        self.externalQuery = externalQuery
        self.submitCount = submitCount
        _searchText = State(
            initialValue: SashimiMediaSearchQuery.normalizedTerm(initialQuery ?? "")
        )
    }

    /// The live query, wherever it's stored.
    private var currentQuery: String {
        get { externalQuery?.wrappedValue ?? searchText }
        nonmutating set {
            if let externalQuery {
                externalQuery.wrappedValue = newValue
            } else {
                searchText = newValue
            }
        }
    }

    // Same column math as MobileLibraryBrowseView so search results read as
    // the same surface as library browsing.
    private func gridMetrics(availableWidth: CGFloat) -> (columns: [GridItem], cardWidth: CGFloat) {
        let spacing = MobileSpacing.md
        let avail = availableWidth - spacing * 2
        let target: CGFloat = sizeClass == .compact ? 118 : 165
        let count = max(2, Int((avail + spacing) / (target + spacing)))
        let cardWidth = floor((avail - spacing * CGFloat(count - 1)) / CGFloat(count))
        let cols = Array(repeating: GridItem(.fixed(cardWidth), spacing: spacing), count: count)
        return (cols, cardWidth)
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                if currentQuery.isEmpty {
                    if recentSearches.isEmpty {
                        ContentUnavailableView(
                            "Search",
                            systemImage: "magnifyingglass",
                            description: Text("Search for movies, shows, and more.")
                        )
                        .frame(minHeight: 300)
                    } else {
                        recentSearchesSection
                    }
                } else if isSearching && searchResults.isEmpty && !seerr.isVisible {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else if searchResults.isEmpty && !seerr.isVisible {
                    Group {
                        if let searchServerWarning {
                            ContentUnavailableView(
                                "Servers Unavailable",
                                systemImage: "server.rack",
                                description: Text(searchServerWarning)
                            )
                        } else {
                            ContentUnavailableView(
                                "No Results",
                                systemImage: "magnifyingglass",
                                description: Text("No results found for \"\(currentQuery)\"")
                            )
                        }
                    }
                    .frame(minHeight: 300)
                } else {
                    resultsGrid(metrics: gridMetrics(availableWidth: geo.size.width))
                }
            }
        }
        .background(MobileColors.background)
        .modifier(SystemSearchChrome(isEnabled: externalQuery == nil, text: $searchText))
        .fullScreenCover(item: $selectedSource) { source in
            NavigationStack {
                ServerScopedMediaDetailView(source: source)
            }
        }
        .seerrDetailCover(item: $seerrTarget)
        .sheet(item: $selectedGroup) { group in
            ServerMediaSourcePickerView(group: group) { source in
                selectedSource = source
            }
            .dismissesOnOutsideTap()
        }
        .onChange(of: currentQuery) { _, newValue in
            guard !isApplyingInitialQuery else { return }
            searchTask?.cancel()
            let query = newValue
            searchTask = Task {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                await performSearch(query: query)
            }
            // Debounced history commit: only record queries the user settled
            // on (1.5s pause) that produced results.
            historyTask?.cancel()
            historyTask = Task {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled, recordsHistory(query) else { return }
                recentSearches = RecentSearches.add(query)
            }
        }
        .onChange(of: submitCount) { _, _ in
            submitNow()
        }
        .task(id: initialQuery) {
            guard let initialQuery, !initialQuery.isEmpty else {
                // A header-owned query outlives this view (the tab's stack is
                // rebuilt on re-selection), so rerun it rather than show
                // "No Results" for text that was never searched here.
                if externalQuery != nil, !currentQuery.isEmpty, searchResults.isEmpty {
                    await performSearch(query: currentQuery)
                }
                return
            }
            let normalizedQuery = SashimiMediaSearchQuery.normalizedTerm(initialQuery)
            guard !normalizedQuery.isEmpty else {
                onInitialQueryConsumed?()
                return
            }

            isApplyingInitialQuery = currentQuery != normalizedQuery
            if isApplyingInitialQuery {
                currentQuery = normalizedQuery
            }
            defer {
                isApplyingInitialQuery = false
                // A canceled task must still acknowledge the one-shot route;
                // otherwise a recreated search view replays the same request.
                onInitialQueryConsumed?()
            }
            await performSearch(query: normalizedQuery)
            guard !Task.isCancelled else { return }
        }
        .onDisappear {
            searchTask?.cancel()
            historyTask?.cancel()
            // Covers a view that disappears before its .task is scheduled.
            onInitialQueryConsumed?()
        }
    }

    // MARK: - Recent searches (chips)

    private var recentSearchesSection: some View {
        VStack(alignment: .leading, spacing: MobileSpacing.sm) {
            Text("Recent Searches")
                .font(MobileTypography.headline)
                .foregroundStyle(MobileColors.textPrimary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: MobileSpacing.xs) {
                    ForEach(recentSearches, id: \.self) { query in
                        Button {
                            currentQuery = query
                        } label: {
                            Label(query, systemImage: "clock.arrow.circlepath")
                                .font(MobileTypography.bodySmall)
                                .foregroundStyle(MobileColors.textPrimary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(MobileColors.cardBackground)
                                .clipShape(Capsule())
                        }
                    }

                    Button {
                        recentSearches = RecentSearches.clear()
                    } label: {
                        Text("Clear")
                            .font(MobileTypography.bodySmall)
                            .foregroundStyle(MobileColors.link)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .overlay(Capsule().stroke(MobileColors.cardBackground, lineWidth: 1))
                    }
                }
            }
        }
        .padding(.horizontal, MobileSpacing.md)
        .padding(.top, MobileSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Results grid

    private func resultsGrid(metrics: (columns: [GridItem], cardWidth: CGFloat)) -> some View {
        VStack(alignment: .leading, spacing: MobileSpacing.sm) {
            Text(searchResults.isEmpty ? "Nothing in your library"
                 : searchResults.count == 1 ? "1 result" : "\(searchResults.count) results")
                .font(MobileTypography.caption)
                .foregroundStyle(MobileColors.textTertiary)
                .padding(.horizontal, MobileSpacing.md)

            if let searchServerWarning {
                Label(searchServerWarning, systemImage: "exclamationmark.triangle")
                    .font(MobileTypography.captionSmall)
                    .foregroundStyle(MobileColors.textSecondary)
                    .padding(.horizontal, MobileSpacing.md)
            }

            LazyVGrid(columns: metrics.columns, alignment: .leading, spacing: MobileSpacing.md) {
                ForEach(searchResults) { result in
                    VStack(alignment: .leading, spacing: MobileSpacing.xs) {
                        Button {
                            select(result)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                MobileRecentlyAddedCard(
                                    item: result.primary.item,
                                    width: metrics.cardWidth,
                                    libraryName: result.primary.item.libraryName,
                                    isCircular: result.primary.item.libraryName?
                                        .localizedCaseInsensitiveContains("youtube") == true,
                                    isLandscape: false,
                                    badgeCount: nil,
                                    serverURL: result.primary.serverURL,
                                    serverID: result.primary.serverID
                                )
                                Text(searchResultSubtitle(result.primary.item))
                                    .font(MobileTypography.captionSmall)
                                    .foregroundStyle(MobileColors.textTertiary)
                                    .lineLimit(1)
                            }
                            .frame(width: metrics.cardWidth)
                        }
                        .buttonStyle(.plain)

                        ServerAvailabilityBadgeView(sources: result.sources)
                            .frame(width: metrics.cardWidth, alignment: .leading)
                    }
                }
            }
            .padding(.horizontal, MobileSpacing.md)

            if seerr.isVisible {
                MobileSeerrSearchRow(
                    title: sizeClass == .compact ? String(localized: "Not in your library") : seerr.sectionTitle,
                    items: seerr.items,
                    cardWidth: sizeClass == .compact ? PhoneSizing.posterWidth : MobileSizing.posterWidth
                ) { item in
                    seerrTarget = item.target
                }
                .padding(.top, MobileSpacing.md)
            }
        }
        .padding(.top, MobileSpacing.xs)
    }

    private func performSearch(query: String) async {
        guard !query.isEmpty else {
            if currentQuery == query {
                searchResults = []
                resultsQuery = nil
                searchServerWarning = nil
                isSearching = false
                seerr.clear()
            }
            return
        }

        guard currentQuery == query else { return }

        isSearching = true
        searchServerWarning = nil
        defer {
            if currentQuery == query {
                isSearching = false
            }
        }

        let search = await MobileSearch.run(query: query)
        guard !Task.isCancelled, currentQuery == query else { return }
        let activeServerID = await MainActor.run { SessionManager.shared.activeServerId }
        searchResults = ServerMediaResultGrouping.groups(
            from: search.results,
            preferredServerID: activeServerID
        )
        resultsQuery = query
        searchServerWarning = search.warning
        // After the library results are up: Seerr's row leaves out anything
        // they already show.
        await seerr.search(query: query, library: search.results.map(\.item))
    }

    /// Return in the header field: skip the debounce and record the query.
    private func submitNow() {
        let submitted = currentQuery
        searchTask?.cancel()
        historyTask?.cancel()
        searchTask = Task {
            await performSearch(query: submitted)
            guard !Task.isCancelled, recordsHistory(submitted) else { return }
            recentSearches = RecentSearches.add(submitted)
        }
    }

    private func recordsHistory(_ query: String) -> Bool {
        SearchHistoryCommit.shouldRecord(query: query, currentQuery: currentQuery,
                                         resultsQuery: resultsQuery, hasResults: !searchResults.isEmpty)
    }

    private func select(_ group: ServerMediaResultGroup) {
        if group.sources.count == 1, let source = group.sources.first {
            selectedSource = source
        } else {
            selectedGroup = group
        }
    }
}

/// iPhone's navigation-bar title and system search field. The iPad hides the
/// system bar and puts its search field in MainNavigationView's header.
///
/// The field is always shown (#752): with the default placement iOS tucks it
/// under the large title until the list is pulled down, so the Search tab
/// opened looking like it had no search field. Opening the tab with no query
/// also activates the field, ready to type.
private struct SystemSearchChrome: ViewModifier {
    let isEnabled: Bool
    @Binding var text: String
    @State private var isFieldActive = false

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .navigationTitle("Search")
                .searchable(
                    text: $text,
                    isPresented: $isFieldActive,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Movies, shows, and more"
                )
                .onAppear {
                    if text.isEmpty { isFieldActive = true }
                }
        } else {
            content
        }
    }
}
