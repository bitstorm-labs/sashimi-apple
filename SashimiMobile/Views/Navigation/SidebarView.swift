import SwiftUI
import NukeUI

enum SidebarSelection: Hashable {
    case home
    case finTV
    case search
    case downloads
    case settings
    /// Shared lists.
    case lists
    /// Seerr requests (#845), while a Seerr account is connected.
    case requests
    /// The admin Server dashboard (#845).
    case dashboard
    /// The Watchlist's Spotlight page (#894).
    case watchlist
    case library(id: String, name: String, collectionType: String?)

    var displayName: String {
        switch self {
        case .home: return String(localized: "Home")
        case .finTV: return "SashimiTV"
        case .search: return String(localized: "Search")
        case .downloads: return String(localized: "Downloads")
        case .settings: return String(localized: "Settings")
        case .lists: return String(localized: "Lists")
        case .requests: return String(localized: "Requests")
        case .dashboard: return String(localized: "Dashboard")
        case .watchlist: return WatchlistText.name
        case .library(_, let name, _): return name
        }
    }

    /// The hover tooltip on the rail icon (Mac, iPad with a pointer). The
    /// collapsed rail is icons only, so this is how a pointer user learns what
    /// each one opens (#743). Never empty: a library the server sent without a
    /// name still says what it is.
    var helpLabel: String {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? String(localized: "Library") : name
    }

    /// The account button's tooltip: whose account it is and what it does.
    static func accountHelpLabel(userName: String?) -> String {
        let name = userName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? String(localized: "Account and servers") : String(localized: "\(name) — Switch server")
    }

    /// The menu entry a user can hide (#753); nil for the ones always shown.
    var railDestination: RailOrder.Destination? {
        switch self {
        case .finTV: return .finTV
        case .lists: return .lists
        case .requests: return .requests
        case .dashboard: return .dashboard
        case .watchlist: return .watchlist
        case .search: return .search
        case .downloads: return .downloads
        case .library(let id, _, _): return .library(id)
        case .home, .settings: return nil
        }
    }

    /// Sections that work without the server: Home (as the offline Home),
    /// Downloads and Settings.
    var isAvailableOffline: Bool {
        switch self {
        case .home, .downloads, .settings: return true
        case .finTV, .search, .library, .lists, .requests, .dashboard, .watchlist: return false
        }
    }

    /// Whether the section's own page draws controls in the navigation bar,
    /// so the rail must not hide it: a library's search, Shuffle, View, Sort
    /// and Filter, and the Watchlist's Add and menu (#1018). The others have
    /// nothing there but a title.
    var hasNavigationBarControls: Bool {
        switch self {
        case .library, .watchlist: return true
        case .home, .finTV, .search, .downloads, .settings, .lists, .requests, .dashboard: return false
        }
    }

    /// The section to show once the rail changes to `railItems`. A section
    /// that has left the rail goes Home: signed out of Seerr or no longer an
    /// administrator on Requests or Dashboard, and as much a library or
    /// SashimiTV hidden from Home & Side Menu while open.
    /// Search stays: the Mac's Find command opens it even when it is
    /// hidden from the menu. A library matches by id, so one renamed on the
    /// server is still the same section.
    static func kept(_ selection: SidebarSelection, railItems: [SidebarSelection]) -> SidebarSelection {
        guard selection != .search, !railItems.contains(selection) else { return selection }
        if let destination = selection.railDestination,
           railItems.contains(where: { $0.railDestination == destination }) {
            return selection
        }
        return .home
    }

    var icon: String {
        switch self {
        case .home: return "house"
        case .finTV: return "antenna.radiowaves.left.and.right"
        case .search: return "magnifyingglass"
        case .downloads: return "arrow.down.circle"
        case .settings: return "gearshape"
        case .lists: return "list.bullet.rectangle"
        case .requests: return RailOrder.requestsIcon
        case .dashboard: return RailOrder.dashboardIcon
        case .watchlist: return RailOrder.watchlistIcon
        case .library(_, let name, let collectionType):
            // Same symbols as the tvOS rail.
            return RailOrder.libraryIcon(name: name, collectionType: collectionType)
        }
    }
}

struct MainNavigationView: View {
    @State private var selection: SidebarSelection = .home
    /// The rail is always on screen; this is whether it is expanded to
    /// icon + label over the content.
    @State private var railExpanded = false
    @StateObject private var libraryViews = LibraryViewsModel()
    @State private var navigationResetId: Int = 0
    @ObservedObject private var sessionManager = SessionManager.shared
    @State private var showAddServer = false
    /// Downloads opened from a download toast is a
    /// sheet over whatever is showing, so Done returns exactly there. Switching
    /// the section instead rebuilt the NavigationStack and left no way back to
    /// the screen the viewer came from (iPad feedback).
    @State private var showingDownloads = false
    @ObservedObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var networkMonitor = NetworkMonitor.shared
    /// The Search tab's query. It lives here, not in MobileSearchView, because
    /// the field that edits it is in `searchHeaderBar` (#126).
    @State private var searchQuery = ""
    @State private var searchSubmitCount = 0
    @FocusState private var searchFieldFocused: Bool
    /// The menu bar's ⌘1…⌘9, ⌘F and ⌘, land here.
    @ObservedObject private var commandCenter = AppCommandCenter.shared
    @ObservedObject private var homeRows = HomeRowSettings.shared
    @ObservedObject private var sideMenu = SideMenuSettings.shared
    /// Requests is in the rail while a Seerr account is connected (#845).
    @ObservedObject private var seerr = SeerrSession.shared
    /// The Watchlist is in the rail unless the server has none (#894).
    @ObservedObject private var watchlist = WatchlistStore.shared

    var body: some View {
        ZStack(alignment: .leading) {
            // Main content, laid out beside the collapsed rail. It never
            // moves: the expanded rail is drawn over it. Only Search has a
            // header strip (its field). Everything stops at the status bar:
            // clipped to the safe area, so full-bleed backdrops and scrolled
            // rows don't run up behind the clock and battery.
            VStack(spacing: 0) {
                if showsHeaderSearch {
                    searchHeaderBar
                }

                NavigationStack {
                    detailView
                        .navigationBarHidden(!showsNavigationBar)
                }
                .id("\(selection)-\(navigationResetId)")
            }
            // Top edge only: lists still scroll under the home indicator.
            .mask(Rectangle().ignoresSafeArea(edges: .bottom))
            .padding(.leading, SidebarRailMetrics.collapsedWidth)
            // VoiceOver stays in the open menu, as a finger does.
            .accessibilityHidden(railExpanded)

            // Dims the content while the rail is expanded; tapping it collapses.
            if railExpanded {
                Color.black.opacity(0.3)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { collapseRail() }
                    .transition(.opacity)
                    .accessibilityLabel("Close menu")
                    .accessibilityAddTraits(.isButton)
            }

            SidebarRail(
                items: railItems,
                selection: selection,
                downloadActivity: railDownloadActivity,
                isOffline: !networkMonitor.isOnline,
                isExpanded: $railExpanded,
                onSelect: select
            ) { expanded in
                VStack(alignment: expanded ? .leading : .center, spacing: 12) {
                    if libraryViews.loadFailed && networkMonitor.isOnline {
                        RailRetryLibrariesButton(showsLabel: expanded) {
                            Task { await libraryViews.load() }
                        }
                    }
                    accountMenu(showsName: expanded)
                }
            }
            // VoiceOver's "go back" gesture closes the menu.
            .accessibilityAction(.escape) { collapseRail() }
        }
        // Behind the status bar, now that the content stops below it.
        .background(MobileColors.background.ignoresSafeArea())
        .task {
            await libraryViews.load()
        }
        .sheet(isPresented: $showAddServer) {
            MobileAddServerSheet()
                .dismissesOnOutsideTap()
        }
        // Downloads play: the player opens over the window, not the sheet.
        .playerSheet(isPresented: $showingDownloads) {
            NavigationStack {
                DownloadsListView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingDownloads = false }
                        }
                    }
            }
        }
        .downloadToast {
            showingDownloads = true
        }
        .onAppear {
            if !networkMonitor.isOnline {
                leaveUnavailableSection()
            }
        }
        .onChange(of: networkMonitor.isOnline) { _, isOnline in
            if isOnline {
                // Launched offline, the rail has no libraries yet.
                if libraryViews.libraries.isEmpty {
                    Task { await libraryViews.load() }
                }
            } else {
                leaveUnavailableSection()
            }
        }
        .onChange(of: railItems, initial: true) { _, items in
            commandCenter.updateRailItems(items)
            let kept = SidebarSelection.kept(selection, railItems: items)
            if kept != selection { selection = kept }
        }
        .onDisappear {
            commandCenter.updateRailItems([])
        }
        .onChange(of: commandCenter.navigationRequest) { _, request in
            handleNavigationRequest(request)
        }
        .onChange(of: selection) { _, newSelection in
            if newSelection == .search {
                focusSearchFieldIfTyping()
            } else {
                // Leaving the tab ends the search, as it did when the query
                // was the search view's own state.
                searchFieldFocused = false
                searchQuery = ""
            }
        }
    }

    private var railItems: [SidebarSelection] {
        let available = RailOrder.mobileConditionalDestinations(
            seerr: seerr.state, canViewDashboard: sessionManager.canViewServerDashboard, hasWatchlist: RailOrder.hasWatchlist(watchlist.availability),
            hasSavedDownloads: downloadManager.hasSavedDownloads, capabilities: sessionManager.activeCapabilities)
        return SidebarSelection.railItems(rowConfigs: homeRows.rows, libraries: libraryViews.libraries, hidden: sideMenu.hidden,
                                          savedOrder: homeRows.sideMenuOrder, available: available, capabilities: sessionManager.activeCapabilities)
    }

    /// A menu-bar section change (⌘1…⌘9, ⌘F, ⌘,). Unlike a rail tap it never
    /// starts the current section over: ⌘F on Search just focuses the field.
    private func handleNavigationRequest(_ request: AppCommandCenter.NavigationRequest?) {
        guard let request else { return }
        commandCenter.consumeNavigationRequest(id: request.id)
        guard networkMonitor.isOnline || request.selection.isAvailableOffline else { return }
        if selection != request.selection {
            selection = request.selection
        } else if request.focusesSearch {
            focusSearchFieldIfTyping()
        }
        collapseRail()
    }

    /// Not offline: `detailView` shows the offline Home then.
    private var showsNavigationBar: Bool {
        selection.hasNavigationBarControls && networkMonitor.isOnline
    }

    private var showsHeaderSearch: Bool {
        selection == .search && networkMonitor.isOnline
    }

    /// The connection dropped while on a section that needs the server:
    /// Home (now the offline Home) is where the downloads are.
    private func leaveUnavailableSection() {
        guard !selection.isAvailableOffline else { return }
        selection = .home
    }

    /// Opening Search puts the caret in the field.
    private func focusSearchFieldIfTyping() {
        // The field is inserted by this same update; focus it on the next
        // pass, once it exists.
        DispatchQueue.main.async {
            searchFieldFocused = true
        }
    }

    /// A rail tap: switch section, or start the current one over when it is
    /// tapped again. Either way the rail collapses back to its icon strip.
    private func select(_ item: SidebarSelection) {
        guard networkMonitor.isOnline || item.isAvailableOffline else { return }
        if selection == item {
            navigationResetId += 1
            if item == .search {
                // Re-selecting Search starts over, as the rebuilt view did
                // when it owned the query.
                searchQuery = ""
                focusSearchFieldIfTyping()
            }
        } else {
            selection = item
        }
        collapseRail()
    }

    private func collapseRail() {
        withAnimation(SidebarRailMetrics.animation) {
            railExpanded = false
        }
    }

    /// Quick server switcher (iPad equivalent of the phone's logo-tap menu),
    /// pinned to the foot of the rail and drawn like the tvOS rail's avatar:
    /// the user's picture, with their name and "Switch server" beside it when
    /// the rail is expanded.
    private func accountMenu(showsName: Bool) -> some View {
        Menu {
            AccountMenuItems { showAddServer = true }
        } label: {
            HStack(spacing: 12) {
                userAvatarView
                if showsName {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sessionManager.currentUserName ?? String(localized: "Account"))
                            .font(MobileTypography.scaled(16, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("Switch server")
                            .font(MobileTypography.scaled(13))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .lineLimit(1)
                    .transition(.opacity)
                }
            }
            // Centres the avatar on the icon column of the rows above.
            .padding(
                .horizontal,
                showsName ? (SidebarRailMetrics.iconWidth - SidebarRailMetrics.avatarSize) / 2
                    + SidebarRailMetrics.expandedRowInset : 0
            )
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Account and servers")
        .help(SidebarSelection.accountHelpLabel(userName: sessionManager.currentUserName))
        // The open menu isn't reliably rebuilt when plex.tv answers: warm
        // its Plex rows while the rail is on screen.
        .task { await ServerSwitcherModel.shared.warm() }
    }

    /// The Search section's field (#126), the one screen with a header strip.
    private var searchHeaderBar: some View {
        HeaderSearchField(
            text: $searchQuery,
            isFocused: $searchFieldFocused,
            onSubmit: { searchSubmitCount += 1 }
        )
        .frame(maxWidth: .infinity)
        .frame(minHeight: SidebarRailMetrics.barContentHeight)
        .padding(.horizontal, MobileSpacing.md + MobileSpacing.xs)
        .padding(.vertical, MobileSpacing.sm)
        .background(MobileColors.background)
    }

    /// The tvOS rail's avatar: the user's picture over an accent gradient,
    /// which shows (with a person glyph) until the picture loads or if it can't.
    private var userAvatarView: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [MobileColors.accent, MobileColors.accent.opacity(0.6)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )
            Image(systemName: "person.fill")
                .font(MobileTypography.scaled(17))
                .foregroundStyle(MobileColors.onAccent)
            if let avatar = sessionManager.avatarRequest {
                LazyImage(request: avatar) { state in
                    if let image = state.image {
                        image.resizable().scaledToFill()
                    }
                }
                .pipeline(SashimiImagePipeline.shared)
                .clipShape(Circle())
            }
        }
        .frame(width: SidebarRailMetrics.avatarSize, height: SidebarRailMetrics.avatarSize)
    }

    @ViewBuilder
    private var detailView: some View {
        // Offline, Home is the downloads. A section that needs the server is
        // switched to Home as the connection drops; until that lands it shows
        // the same thing rather than a screen of failed requests.
        if !networkMonitor.isOnline && (selection == .home || !selection.isAvailableOffline) {
            OfflineHomeView()
        } else {
            switch selection {
            case .home:
                MobileHomeView()
            case .finTV:
                MobileGuideView()
            case .search:
                MobileSearchView(
                    query: $searchQuery,
                    submitCount: searchSubmitCount
                )
            case .downloads:
                DownloadsListView()
            case .settings:
                MobileSettingsView()
            case .lists:
                MobileListsView()
            case .requests:
                MobileRequestsPage()
            case .dashboard:
                MobileServerDashboardView()
            case .watchlist:
                MobileWatchlistView()
            case .library(let id, let name, let collectionType):
                MobileLibraryBrowseView(
                    libraryId: id,
                    libraryName: name,
                    collectionType: collectionType
                )
                .navigationTitle(name)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    /// Global download activity for the rail's Downloads row: the progress
    /// ring with the active + queued count while anything downloads, the
    /// speed, and how many failed.
    private var railDownloadActivity: RailDownloadActivity {
        RailDownloadActivity(
            snapshot: downloadManager.activitySnapshot,
            speed: downloadManager.downloadSpeed,
            // Published by the manager: a SwiftData fetch here ran on
            // every redraw, twice a second while anything downloads.
            failedCount: downloadManager.failedCount
        )
    }
}

/// The account menu's items on iPhone (logo) and iPad (rail avatar): switch
/// server, add a server. Requests has its own place now (the iPad rail, the
/// iPhone's Libraries tab, #845).
struct AccountMenuItems: View {
    let onAddServer: () -> Void
    @ObservedObject private var sessionManager = SessionManager.shared
    @ObservedObject private var switcher = ServerSwitcherModel.shared
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn

    var body: some View {
        // "Server · account", and the Plex account's servers not saved yet
        // under their own heading (#958). Asked for as the menu opens.
        Section {
            ForEach(ServerSwitcherText.entries(for: sessionManager.servers)) { entry in
                ServerMenuItem(
                    entry: entry, isActive: entry.id == sessionManager.activeServerId, readsInFull: isVoiceOverOn
                ) {
                    Task { await sessionManager.switchServer(to: entry.id) }
                }
            }
        }
        .onAppear { Task { await switcher.refresh() } }
        let shared = switcher.sharedPlexChoices
        if !shared.isEmpty {
            Section(ServerSwitcherText.morePlexServers) {
                ForEach(shared) { choice in
                    Button(ServerSwitcherText.label(for: choice)) {
                        Task { await switcher.add(choice) }
                    }
                }
            }
        }
        Divider()
        Button(action: onAddServer) {
            Label("Add Server…", systemImage: "plus")
        }
    }
}

/// A saved server in the account menu, with its address underneath where
/// another entry reads the same (#1177).
struct ServerMenuItem: View {
    let entry: ServerSwitcherEntry
    let isActive: Bool
    /// VoiceOver reads what the menu shows, whatever label the button has: it
    /// gets the address uncut.
    let readsInFull: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // A second text is the item's small line underneath.
            Text(entry.title)
            if let address = readsInFull ? entry.address : entry.shownAddress { Text(address) }
            if isActive { Image(systemName: "checkmark") }
        }
    }
}
