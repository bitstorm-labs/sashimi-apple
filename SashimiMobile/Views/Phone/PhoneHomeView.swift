import SwiftUI

struct PhoneHomeView: View {
    @StateObject private var viewModel = HomeViewModel()
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var rowSettings = HomeRowSettings.shared
    @ObservedObject private var sharedLists = SharedListsStore.shared
    @StateObject private var channelsViewModel = ChannelsViewModel()
    @State private var tunedChannel: TunedChannel?
    @StateObject private var channelTuner = ChannelTuner()
    @State private var tuneFailure: ChannelTuneFailure?
    /// The Seerr requests row's model and the pages it opens (#861).
    @StateObject private var seerrRequests = SeerrRequestsModel()
    @State private var seerrTarget: SeerrTarget?
    @State private var seerrItem: BaseItemDto?
    @State private var showManageChannels = false
    @ObservedObject private var sessionManager = SessionManager.shared
    @State private var showAddServer = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MobileSpacing.lg) {
                MobileWrappedHomeRow(continueWatchingWidth: PhoneSizing.continueWatchingWidth)
                if viewModel.isLoading && viewModel.continueWatchingItems.isEmpty {
                    LoadingWheel()
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else {
                    contentView
                }
            }
            .padding(.vertical, MobileSpacing.sm)
        }
        .background(MobileColors.background)
        .continueWatchingRemovalToast(viewModel)
        .channelTuneFailure($tuneFailure)
        .seerrHomeRequests(seerrRequests, target: $seerrTarget, item: $seerrItem)
        .navigationBarHidden(true)
        .safeAreaInset(edge: .top) {
            HStack(spacing: 8) {
                // Logo taps open the server quick-switcher (phone equivalent
                // of the tvOS avatar menu).
                Menu {
                    AccountMenuItems { showAddServer = true }
                } label: {
                    HStack(spacing: 8) {
                        Image("SidebarLogo")
                            .resizable().scaledToFit()
                            .frame(width: 40, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                        Text("Sashimi")
                            .font(MobileTypography.scaled(20, weight: .bold))
                            .foregroundStyle(MobileColors.textPrimary)
                    }
                }
                // Warm the menu's Plex rows before it opens (see SidebarView).
                .task { await ServerSwitcherModel.shared.warm() }
                Spacer()
            }
            .padding(.horizontal, MobileSpacing.md)
            .padding(.vertical, MobileSpacing.xs)
            .background(MobileColors.background)
        }
        .sheet(isPresented: $showAddServer) {
            MobileAddServerSheet()
                .dismissesOnOutsideTap()
        }
        .refreshable {
            await viewModel.loadContent()
        }
        .task {
            rowSettings.use(serverID: SessionManager.shared.activeServerId)
            await viewModel.loadContent()
            // After the main content: a server without the Channels plugin
            // answers 404 and yields an empty row, so this must never gate the
            // rest of Home on it.
            await channelsViewModel.load()
            await channelsViewModel.keepCurrent()
        }
        .fullScreenCover(item: $tunedChannel) { tuned in
            MobilePlayerView(item: tuned.item, channelContext: tuned.context)
        }
        .onChange(of: tunedChannel) { oldValue, newValue in
            // Coming back from a channel: the schedule moved on while it
            // played, so the cards are stale by definition.
            if oldValue != nil && newValue == nil {
                Task { await channelsViewModel.load() }
            }
        }
        .sheet(isPresented: $showManageChannels) { MobileManageChannelsView().dismissesOnOutsideTap() }
        .onReceive(NotificationCenter.default.publisher(for: .sashimiChannelsDidChange)) { _ in
            Task { await channelsViewModel.load() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Back from the background: something may have been watched on
            // another device. Reload if what Home shows has gone stale.
            guard phase == .active else { return }
            Task { await viewModel.refreshIfStale() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sashimiTitleDidChange)) { _ in
            Task { await viewModel.loadContent() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .playbackDidStop)) { _ in
            Task {
                try? await Task.sleep(for: .seconds(0.5))
                await viewModel.loadContent()
            }
        }
        .onChange(of: viewModel.libraries) { _, libraries in
            rowSettings.updateLibraries(libraries)
        }
        // A server with none (or only Music) never changes `libraries`; its
        // saved rows still have to go.
        .onChange(of: viewModel.hasLibraryList) { _, _ in
            rowSettings.updateLibraries(viewModel.libraries)
        }
        .sharedListHomeSync(rowSettings)
    }

    @ViewBuilder
    private var contentView: some View {
        let enabledRows = rowSettings.rows.filter { $0.isEnabled }
        ForEach(enabledRows) { row in
            rowView(for: row)
        }

        if viewModel.continueWatchingItems.isEmpty && viewModel.libraries.isEmpty {
            ContentUnavailableView(
                "No Content",
                systemImage: "tv",
                description: Text("Start watching something to see it here.")
            )
            .frame(maxWidth: .infinity, minHeight: 300)
        }
    }

    private func removeFromContinueWatching(_ item: BaseItemDto) {
        Task { await viewModel.removeFromContinueWatching(item) }
    }

    @ViewBuilder
    private func rowView(for row: HomeRowConfig) -> some View {
        switch row.type {
        case .builtIn(.continueWatching):
            if !viewModel.continueWatchingItems.isEmpty {
                let libNames = viewModel.continueWatchingLibraryNames
                MobileContinueWatchingRow(
                    items: viewModel.continueWatchingItems,
                    libraryNames: libNames,
                    cardWidth: PhoneSizing.continueWatchingWidth,
                    onRemove: removeFromContinueWatching
                ) { item in
                    PhoneDetailView(item: item, libraryName: libNames[item.id])
                }
            }

        case .builtIn(.requests):
            if seerrRequests.showsHomeRow {
                MobileSeerrHomeRow(requests: seerrRequests, cardWidth: PhoneSizing.posterWidth, openTarget: $seerrTarget, openItem: $seerrItem)
            }

        case .builtIn(.channels):
            if !channelsViewModel.cards.isEmpty {
                MobileChannelsRow(
                    cards: channelsViewModel.cards,
                    cardWidth: PhoneSizing.channelCardWidth,
                    onManage: sessionManager.canManageChannels(serverID: nil) ? { showManageChannels = true } : nil
                ) { card in
                    tuneToChannel(card)
                }
            }

        case .library(let libraryId, let libraryName):
            let library = viewModel.libraries.first(where: { $0.id == libraryId })
            MobileRecentlyAddedRow(
                libraryId: libraryId,
                libraryName: libraryName,
                collectionType: library?.collectionType,
                cardWidth: PhoneSizing.posterWidth
            ) { item in
                AdaptiveDetailView(item: item, libraryName: libraryName)
            }

        case .list(let listId, _):
            if SessionManager.shared.activeCapabilities.lists, let row = sharedLists.rows[listId], !row.contents.items.isEmpty {
                MobileSharedListRow(row: row, cardWidth: PhoneSizing.posterWidth) { item in
                    AdaptiveDetailView(item: item, libraryName: item.libraryName)
                }
            }
        }
    }

    private func tuneToChannel(_ card: ChannelCard) {
        Task {
            switch await channelTuner.tune(to: card.channel.id) {
            case .tuned(let tuned):
                tunedChannel = tuned
            case .offAir:
                // Went off air since the row loaded: reload it, so it says so.
                await channelsViewModel.load()
            case .failed:
                tuneFailure = ChannelTuneFailure(channelName: card.channel.name)
            case .busy:
                break
            }
        }
    }
}
