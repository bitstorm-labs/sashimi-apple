import SwiftUI

struct HomeView: View {
    /// How often Home re-fetches its rows while nothing covers it.
    private static let autoRefreshInterval: TimeInterval = 30
    /// Debug-only: lets the app settle before `SASHIMI_TUNE_STATION` tunes.
    private static let debugTuneDelaySeconds: UInt64 = 8

    /// The parent focus scope (from MainTabView) so the hero can claim default
    /// focus on Home — otherwise focus lands on the nav rail instead.
    var focusNamespace: Namespace.ID?
    /// Fired when the hero first has content — lets the parent pull focus off
    /// the rail (which grabbed it while the hero was still loading).
    var onHeroReady: (() -> Void)?
    /// Hands focus to Home's default through the parent's rail-drift guard;
    /// used when "Hide Wrapped" removes the focused Wrapped row.
    var onFocusHomeDefault: (() -> Void)?
    /// A deep-linked player or detail is presented over everything, Home
    /// included (MainTabView's `deepLinkCovering`).
    var deepLinkCovering = false
    /// False while another rail section is shown: MainTabView keeps Home alive
    /// under it (RailSections), so the hero, the refreshes and the default
    /// focus stop here as they did when Home was removed.
    var isShown = true
    /// The card to give focus back to (see `HomeReturn`).
    @StateObject private var homeReturn: HomeReturn
    @StateObject private var viewModel: HomeViewModel
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var channelsViewModel = ChannelsViewModel()
    /// One channel tune at a time; drives the tuning card's spinner.
    @StateObject private var channelTuner = ChannelTuner()
    @ObservedObject private var homeSettings = HomeScreenSettings.shared
    /// Subscribed shared lists. Loaded beside Home, never ahead of it.
    @ObservedObject private var sharedLists = SharedListsStore.shared
    @State private var openList: SharedList?
    /// The Seerr requests row's model and the request page it opened (#861).
    @StateObject private var seerrRequests: SeerrRequestsModel
    @State private var seerrTarget: SeerrTarget?
    @EnvironmentObject private var sessionManager: SessionManager
    @State private var selectedItem: BaseItemDto?
    /// Set when a channel is tuned to. Carries the item and the context that
    /// makes playback ephemeral, so the player opens directly — a channel has
    /// no resume position, and a detail screen would only offer choices that do
    /// not apply to one.
    @State private var tunedChannel: TunedChannel?
    @State private var selectedItemIsYouTube: Bool = false
    @State private var refreshTimer: Timer?
    @State private var heroIndex: Int = 0
    @State private var playingItem: BaseItemDto?  // For immediate playback via Play button
    // Fixed hero wallpaper: dims to black as the rows scroll up over it.
    @State private var heroScrollFade: Double = 0
    // Seeded near the real 32:9 full-width height so the reveal spacer is correct
    // on first render; the GeometryReader corrects it once laid out.
    @State private var heroHeight: CGFloat = 500
    // The id of the item scrolled to the top (0 = hero reveal spacer = "at top").
    @State private var homeTopID: Int?
    @ObservedObject private var wrappedStore = WrappedStore.shared
    /// Stands in for `focusNamespace` when there is none (previews), so the
    /// rows' default-focus modifier never changes the view's identity.
    @Namespace private var standaloneScope

    // Order libraries according to settings

    var body: some View {
        NavigationStack {
            ZStack(alignment: .topLeading) {
                LinearGradient(
                    colors: [SashimiTheme.background, Color.black],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()

                // Fixed hero wallpaper pinned to the top, BEHIND the scrolling
                // rows. It dims to black as the rows scroll up over it, so the
                // content stays readable and the art never fights the cards.
                if isShown, !heroSlides.isEmpty {
                    HeroSection(
                        slides: heroSlides,
                        libraryNames: viewModel.heroItemLibraryNames,
                        currentIndex: $heroIndex,
                        layout: .tv
                    )
                    .overlay(Color.black.opacity(heroScrollFade))
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { heroHeight = geo.size.height }
                                .onChange(of: geo.size.height) { _, newHeight in
                                    heroHeight = newHeight
                                }
                        }
                    )
                    .frame(maxWidth: .infinity, alignment: .top)
                    // Full-bleed to the top edge too — it's a wallpaper pinned to
                    // the top, so no top inset. Nothing important sits at the very
                    // top (the title is at the hero's bottom), so overscan bleed is
                    // fine and looks cleaner than a gap.
                    .ignoresSafeArea(edges: [.top, .horizontal])
                }

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 40) {
                        // Clear spacer revealing the fixed hero above the first row
                        // (a touch less than the hero height so the first row
                        // overlaps the hero's faded bottom edge). id 0 = "at top".
                        Color.clear
                            .frame(height: max(0, heroHeight - 48))
                            .id(0)

                        // Sashimi Wrapped, while the year's window is open:
                        // pinned above every row and Home's default focus, so
                        // launch never scrolls the rows over the hero's text.
                        // Focusing it scrolls back to the top; "Hide Wrapped"
                        // sends focus to the first row through the parent's
                        // guard rather than let the engine drop it on the rail,
                        // and scrolls back to the top so nothing is left
                        // riding over the hero.
                        TVWrappedHomeRow(
                            focusScope: isShown && (returnRowID ?? Self.wrappedRowID) == Self.wrappedRowID ? focusNamespace : nil,
                            onFocused: scrollToTop,
                            onHidden: {
                                onFocusHomeDefault?()
                                DispatchQueue.main.async { scrollToTop() }
                            }
                        )
                        .environment(\.homeRowID, Self.wrappedRowID)
                        .disabled(isHeldBack(Self.wrappedRowID))

                        // Rows in settings order; the hero is a fixed backdrop, so
                        // its config is skipped here. Each row is id'd so the scroll
                        // position can report which one is at the top.
                        ForEach(
                            Array(homeSettings.rowConfigs
                                .filter { $0.isVisible && $0.type != .hero }
                                .enumerated()),
                            id: \.element.id
                        ) { index, config in
                            rowView(for: config)
                                .prefersDefaultFocus(
                                    isShown && focusNamespace != nil && config.id == defaultRowID,
                                    in: focusNamespace ?? standaloneScope
                                )
                                .environment(\.homeRowID, config.id)
                                .disabled(isHeldBack(config.id))
                                .id(index + 1)
                        }

                        // Bottom spacing
                        Spacer()
                            .frame(height: 100)
                    }
                    .scrollTargetLayout()
                }
                .remembersHomeCard(in: homeReturn)
                // tvOS focus-scroll doesn't expose a smooth offset, but it does
                // report which laid-out item is at the top. id 0 is the hero reveal
                // spacer; anything past it means the rows scrolled up over the hero,
                // so dim the wallpaper to black.
                .scrollPosition(id: $homeTopID, anchor: .top)
                .onChange(of: homeTopID) { _, newID in
                    withAnimation(.easeOut(duration: 0.3)) {
                        heroScrollFade = (newID ?? 0) == 0 ? 0 : 1
                    }
                }
                .ignoresSafeArea(edges: .horizontal)
            }
            .fullScreenCover(item: $selectedItem) { item in
                TVItemPage(item: item, forceYouTubeStyle: selectedItemIsYouTube)
            }
            .fullScreenCover(item: $playingItem) { item in
                PlayerView(item: item, startFromBeginning: false)
            }
            .fullScreenCover(item: $tunedChannel) { tuned in
                PlayerView(item: tuned.item, channelContext: tuned.context)
            }
            .fullScreenCover(item: $openList) { list in
                ListDetailView(list: list)
            }
            .seerrHomeRequests(seerrRequests, isShown: isShown, target: $seerrTarget)
            #if DEBUG
            // Test harness: SASHIMI_TUNE_STATION=<channel id> tunes that station
            // straight after launch, so on-device tests of channel flipping do
            // not depend on steering the remote blind through the rail. Debug
            // builds only.
            .task {
                // SASHIMI_TEST_REMINDER=<channel id>: a reminder for that station
                // three minutes out, so the reminder banner can be exercised
                // without waiting for a real airtime.
                if let station = ProcessInfo.processInfo.environment["SASHIMI_TEST_REMINDER"] {
                    StationReminders.shared.toggle(.init(
                        channelID: station, channelName: "Unscripted",
                        title: "Survivor", startsAt: Date().addingTimeInterval(180)))
                    StationReminders.shared.tick()
                }
                guard let station = ProcessInfo.processInfo.environment["SASHIMI_TUNE_STATION"] else { return }
                try? await Task.sleep(nanoseconds: Self.debugTuneDelaySeconds * NSEC_PER_SEC)
                let guide = GuideViewModel()
                guard let tuned = await guide.tuneIn(to: station),
                      let item = try? await JellyfinClient.shared.getItem(itemId: tuned.itemID) else {
                    return
                }
                tunedChannel = TunedChannel(item: item, context: tuned.context)
            }
            #endif
            // Back from a detail view: reload only if Home has gone stale. A
            // played item reloads through .playbackDidEnd and a watched mark
            // marks Home stale (below); refreshing here as well made closing
            // the player reload Home three times.
            .onChange(of: selectedItem) { oldValue, newValue in
                if oldValue != nil && newValue == nil {
                    Task { await viewModel.refreshIfStale() }
                }
            }
            .onChange(of: openList) { oldValue, newValue in
                if oldValue != nil && newValue == nil {
                    Task { await sharedLists.refresh() }
                }
            }
            .onChange(of: playingItem) { oldValue, newValue in
                if oldValue != nil && newValue == nil {
                    Task { await viewModel.refreshIfStale() }
                }
            }
        }
        .task(id: isShown) {
            // Runs again each time Home comes back, and ends when it is hidden.
            guard isShown else { return }
            // Lists load on their own; each row appears when its list has.
            // A server without Lists (Plex) has none to load.
            if listsAllowed { Task { await sharedLists.refresh() } }
            // A return to Home finds its rows already loaded and only
            // refreshes them when stale, with no loading overlay.
            if viewModel.lastLoadedAt == nil && !viewModel.isLoading {
                await viewModel.loadContent()
            } else {
                await viewModel.refreshIfStale()
            }
            homeSettings.updateWithLibraries(viewModel.libraries)
            syncListRows()
            if !viewModel.heroItems.isEmpty { onHeroReady?() }
            // After the main content: a server without the Channels plugin
            // answers 404 and yields an empty row, so this must never gate the
            // rest of Home on it.
            await channelsViewModel.load()
            await keepChannelsCurrent()
        }
        .onChange(of: viewModel.libraries) { _, libraries in
            // A row draws only once it has a config: follow the libraries as
            // they're published, not when the whole load (the slowest
            // library's latest items) ends. The call after loadContent stays
            // for a load that published nothing new.
            homeSettings.updateWithLibraries(libraries)
        }
        .onChange(of: viewModel.heroItems.count) { _, count in
            if count > 0 { onHeroReady?() }
        }
        .onAppear {
            // Loading happens in .task above.
            startAutoRefresh()
            Task { await sharedLists.refresh() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Back from the screensaver, sleep or another app: the 30 s timer
            // does not run while suspended, so reload now if stale -- unless
            // something is playing or open over Home.
            guard phase == .active, !isCovered else { return }
            Task { await viewModel.refreshIfStale() }
        }
        .onChange(of: isCovered) { _, covered in
            // No timer at all while something is over Home: the tick's own
            // guard cannot see a change in `deepLinkCovering`, which the
            // timer's closure captured when it was scheduled.
            if covered { stopAutoRefresh() } else { startAutoRefresh() }
        }
        .onDisappear {
            stopAutoRefresh()
        }
        .onChange(of: homeSettings.needsRefresh) { _, needsRefresh in
            if needsRefresh {
                homeSettings.needsRefresh = false
                // Saved in Settings: one reload on the way back, not one per change.
                guard isShown else { return viewModel.markStale() }
                Task { await viewModel.refresh() }
            }
        }
        .overlay {
            if viewModel.isLoading && viewModel.continueWatchingItems.isEmpty {
                LoadingOverlay()
                    .allowsHitTesting(false) // Allow navigation while loading
            } else if hasNoContent {
                ContentUnavailableView("No Content", systemImage: "tv", description: Text("Start watching something to see it here."))
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: viewModel.removalNotice) { _, notice in
            // tvOS toasts carry no buttons (a focusable toast would pull focus
            // off the row), so the confirmation is plain, as on Roku.
            guard let notice else { return }
            ToastManager.shared.show(notice.message, type: notice.receipt == nil ? .error : .success, duration: 3)
            viewModel.removalNotice = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .playbackDidEnd)) { _ in
            // Played from another section: reload on the way back instead.
            guard isShown else { return viewModel.markStale() }
            Task { await viewModel.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sashimiPlayedStateDidChange)) { _ in
            // A watched mark: from a poster's menu on Home, reload now; from a
            // detail view over Home, when it closes (refreshIfStale above).
            viewModel.markStale()
            if !isCovered { Task { await viewModel.refreshIfStale() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sashimiChannelsDidChange)) { _ in
            Task { await channelsViewModel.load() }
        }
        .onChange(of: sharedLists.subscribedLists) { _, _ in syncListRows() }
        .onChange(of: sharedLists.unloadedListIds) { _, _ in syncListRows() }
        .onChange(of: sharedLists.hasLoaded) { _, _ in syncListRows() }
    }

    /// Gives each subscribed list a Home row (after Continue Watching) and
    /// takes unsubscribed ones away. Waits for the first load of both the
    /// rows and the subscriptions, so nothing is dropped on a slow start.
    private func syncListRows() {
        guard sharedLists.hasLoaded, !homeSettings.rowConfigs.isEmpty else { return }
        let lists = sharedLists.subscribedLists
        homeSettings.updateWithLists(lists, titles: Dictionary(lists.map {
            ($0.id, sharedLists.rowTitle(of: $0))
        }, uniquingKeysWith: { first, _ in first }), keeping: sharedLists.unloadedListIds)
    }

    /// Keep the FinTV row honest while Home is on screen.
    ///
    /// A channel moves on whether or not anyone is looking at Home, so a row
    /// rendered once is wrong within minutes: the thumbnail still shows a
    /// finished programme and the countdown keeps ticking past zero.
    ///
    /// Wake when the soonest programme actually ends rather than on a fixed
    /// tick — a poll shows a finished programme for up to its whole interval,
    /// and that is exactly the moment someone is looking at it. Five minutes is
    /// only a ceiling, for when nothing ends soon and because the schedule can
    /// be rebuilt underneath us when the library changes.
    private func keepChannelsCurrent() async {
        while !Task.isCancelled {
            let wait = ChannelRefreshSchedule.wait(untilSoonestOf: channelsViewModel.cards.compactMap(\.endsAt))
            try? await Task.sleep(nanoseconds: UInt64(wait * Double(NSEC_PER_SEC)))
            guard !Task.isCancelled else { break }
            await channelsViewModel.load()
        }
    }

    /// The hero rotation: what each library last added, with the channels that
    /// are on air right now spread through it (see `HeroRotation.slides`).
    private var heroSlides: [HeroSlide] {
        HeroRotation.slides(libraryItems: viewModel.heroItems, channels: channelsViewModel.cards, hidden: homeSettings.heroHidden(itemLibraryIds: viewModel.heroItemLibraryIds))
    }

    @ViewBuilder
    private func rowView(for config: HomeRowConfig) -> some View {
        if let type = config.type {
            switch type {
            case .hero:
                // The hero is rendered as a fixed backdrop in the body (behind the
                // scrolling rows), so it is never a scrolling row here.
                EmptyView()
            case .requests:
                if seerrRequests.showsHomeRow {
                    SeerrHomeSection(requests: seerrRequests, onOpenTarget: { seerrTarget = $0 }, onOpenLibraryItem: { item in
                        selectedItemIsYouTube = false
                        selectedItem = item
                    })
                }
            case .channels:
                if !channelsViewModel.cards.isEmpty {
                    ChannelsRow(cards: channelsViewModel.cards, tuningChannelID: channelTuner.tuningChannelID) { card in
                        tuneToChannel(card)
                    }
                }
            case .continueWatching:
                if !viewModel.continueWatchingItems.isEmpty {
                    ContinueWatchingRow(
                        items: viewModel.continueWatchingItems,
                        libraryNames: viewModel.continueWatchingLibraryNames,
                        onSelect: { item in
                            // Check if item comes from a library named YouTube
                            let libraryName = viewModel.continueWatchingLibraryNames[item.id] ?? ""
                            let isYouTube = libraryName.lowercased().contains("youtube")
                            selectedItemIsYouTube = isYouTube
                            selectedItem = item
                        },
                        onPlay: { item in
                            playingItem = item
                        },
                        onRemove: { item in
                            Task { await viewModel.removeFromContinueWatching(item) }
                        }
                    )
                    .focusSection()
                }
            }
        } else if let listId = config.listId {
            if listsAllowed, let row = sharedLists.rows[listId], !row.contents.items.isEmpty {
                SharedListHomeRow(
                    row: row,
                    onSelect: { item in
                        selectedItemIsYouTube = item.libraryName?.lowercased().contains("youtube") == true
                        selectedItem = item
                    },
                    onOpenList: { openList = row.list }
                )
                .focusSection()
            }
        } else if let libraryId = config.libraryId,
                  let library = viewModel.libraries.first(where: { $0.id == libraryId }) {
            RecentlyAddedLibraryRow(library: library, refreshToken: viewModel.contentRevision, onSelect: { item in
                selectedItemIsYouTube = library.name.lowercased().contains("youtube")
                selectedItem = item
            })
            .focusSection()
        }
    }
}

// MARK: - Refreshing and tuning

extension HomeView {
    /// A server with no libraries, or only Music (#1163): Home was blank.
    private var hasNoContent: Bool {
        // Channels load last; without waiting for them this flashed up first.
        viewModel.hasLibraryList && channelsViewModel.hasLoaded && viewModel.libraries.isEmpty && heroSlides.isEmpty
            && !wrappedRowShows && !homeSettings.rowConfigs.contains { $0.isVisible && rowIsOnScreen($0) }
    }

    /// Resolve what the channel is airing and open the player on it.
    ///
    /// Resolved fresh at the moment of tuning rather than reusing the card's
    /// data: the row may have been on screen for a while, and a channel moves
    /// on whether or not anyone is looking at it.
    private func tuneToChannel(_ card: ChannelCard) {
        Task {
            let outcome = await channelTuner.tune(
                channelID: card.channel.id,
                resolve: { await channelsViewModel.tuneIn(to: card.channel) },
                item: { try await JellyfinClient.shared.getItem(itemId: $0) }
            )
            switch outcome {
            case .tuned(let tuned):
                tunedChannel = tuned
            case .offAir:
                // Went off air between rendering and pressing. Refresh so the
                // row tells the truth rather than silently doing nothing.
                await channelsViewModel.load()
            case .failed:
                ToastManager.shared.show(ChannelTuner.failureMessage(channelName: card.channel.name))
            case .busy:
                break
            }
        }
    }

    private func startAutoRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: Self.autoRefreshInterval, repeats: true) { _ in
            // Skip while something is presented over Home (see `isCovered`:
            // detail, players, lists, Seerr pages, the Wrapped story, deep
            // links). The fullScreenCovers among them do NOT remove the
            // presenting view -- so .onDisappear never fires and this timer used
            // to keep running for the entire duration of a movie, firing ~25
            // requests every 30 seconds at the same server that is transcoding
            // it. Each tick also republished every @Published on the view model,
            // re-evaluating the whole LazyVStack behind the cover.
            guard !isCovered else { return }
            Task {
                await viewModel.refresh()
            }
        }
    }

    private func stopAutoRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }
}

// MARK: - Default focus

extension HomeView {
    private static let wrappedRowID = "wrapped"

    private var wrappedRowShows: Bool { wrappedStore.showsHomeRow && wrappedStore.wrapped != nil }

    /// Coming back from another section: the row that had focus takes it, not
    /// the first one, which would scroll Home to the top on the way in.
    private var returnRowID: String? {
        guard homeReturn.isPending, let row = homeReturn.card?.row else { return nil }
        if row == Self.wrappedRowID { return wrappedStore.showsHomeRow ? row : nil }
        return homeSettings.rowConfigs.contains { $0.id == row && $0.isVisible && rowIsOnScreen($0) } ? row : nil
    }

    /// A row that must not take focus: a return to another one is due, and
    /// that one is still on Home.
    private func isHeldBack(_ rowID: String) -> Bool {
        guard let onlyRow = homeReturn.onlyRow, returnRowID == onlyRow else { return false }
        return rowID != onlyRow
    }

    /// Home's default focus: the first row on screen, unless the Wrapped row
    /// shows or `returnRowID` names another.
    private var defaultRowID: String? {
        returnRowID ?? HomeDefaultFocusRow.id(in: homeSettings.rowConfigs,
                               wrappedShows: wrappedRowShows,
                               isOnScreen: rowIsOnScreen)
    }

    /// Another section is shown, or something is presented over Home: a detail view, a player (an item,
    /// a SashimiTV channel or a deep link), a list, a Seerr request page or
    /// the Wrapped story. Home stays in the hierarchy under each of them, so
    /// its refreshes would otherwise keep hitting the server, including the
    /// one transcoding what is playing.
    private var isCovered: Bool {
        !isShown || selectedItem != nil || playingItem != nil || tunedChannel != nil || openList != nil
            || seerrTarget != nil || wrappedStore.isStoryPresented || deepLinkCovering
    }

    /// Shared-list rows are the Sashimi Lists plugin's: not on Plex, and
    /// never the last Jellyfin server's rows.
    private var listsAllowed: Bool { sessionManager.activeCapabilities.lists }

    private func scrollToTop() {
        withAnimation(.easeOut(duration: 0.3)) { homeTopID = 0 }
    }

    /// Whether `rowView(for:)` draws anything for `config`; keep the two in step.
    private func rowIsOnScreen(_ config: HomeRowConfig) -> Bool {
        if let type = config.type {
            switch type {
            case .hero: return false
            case .requests: return seerrRequests.showsHomeRow
            case .channels: return !channelsViewModel.cards.isEmpty
            case .continueWatching: return !viewModel.continueWatchingItems.isEmpty
            }
        }
        if let listId = config.listId {
            return listsAllowed && (sharedLists.rows[listId].map { !$0.contents.items.isEmpty } ?? false)
        }
        return config.libraryId.map { id in viewModel.libraries.contains { $0.id == id } } ?? false
    }
}

// MARK: - Hero Layout

extension HeroLayout {
    /// The ten-foot hero the shared `HeroSection` was drawn for: 32:9 of the
    /// content width, every size at its original value. The picture runs
    /// flush to the top edge with no feathered top, like the Roku hero: the
    /// 30pt inset (#636) plus the top feather read as a gap above the art.
    @MainActor static var tv: HeroLayout { HeroLayout(fadesImageTop: false, accent: SashimiTheme.accent) }
}

extension HomeView {
    /// `viewModel`: the one MainTabView keeps across rail sections (tests
    /// pass their own); nil builds a fresh one.
    init(
        focusNamespace: Namespace.ID? = nil,
        onHeroReady: (() -> Void)? = nil,
        onFocusHomeDefault: (() -> Void)? = nil,
        deepLinkCovering: Bool = false,
        isShown: Bool = true,
        homeReturn: HomeReturn? = nil,
        seerrRequests: SeerrRequestsModel? = nil,
        viewModel: HomeViewModel? = nil
    ) {
        self.focusNamespace = focusNamespace
        self.onHeroReady = onHeroReady
        self.onFocusHomeDefault = onFocusHomeDefault
        self.deepLinkCovering = deepLinkCovering
        self.isShown = isShown
        _seerrRequests = StateObject(wrappedValue: seerrRequests ?? SeerrRequestsModel())
        _homeReturn = StateObject(wrappedValue: homeReturn ?? HomeReturn())
        _viewModel = StateObject(wrappedValue: viewModel ?? HomeViewModel())
    }
}

#Preview {
    HomeView()
}
