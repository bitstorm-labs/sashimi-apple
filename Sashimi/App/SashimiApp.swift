import SwiftUI
import NukeUI
import AVFoundation
import os

private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "App")

@main
struct SashimiApp: App {
    @StateObject private var sessionManager = SessionManager.shared
    @ObservedObject private var networkMonitor = NetworkMonitor.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        configureAudioSession()
        SashimiImagePipeline.configureCaches()
        SashimiImagePipeline.install()
        SashimiImagePipeline.resetCachesIfNeeded()
        SettingsSyncService.shared.startApp(layout: HomeRowsSettingsSync(), sideMenu: SideMenuSettingsSync())
    }

    private func configureAudioSession() {
        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playback, mode: .moviePlayback)
            try audioSession.setActive(true)
        } catch {
            logger.error("Failed to configure audio session: \(error.localizedDescription)")
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if let screen = SeerrDemo.screen {
                    SeerrDemoRoot(screen: screen)
                } else if let screen = PlexSignInDemoRoot.screen {
                    PlexSignInDemoRoot(screen: screen)
                } else if let wrapped = WrappedDemo.fixture.flatMap(WrappedDemo.wrapped) {
                    TVWrappedDemoRoot(wrapped: wrapped)
                } else {
                    ContentView()
                }
                #else
                ContentView()
                #endif
            }
            .environmentObject(sessionManager)
            .toastOverlay()
            // A saved Seerr session is checked once at launch; without one,
            // nothing about requests shows anywhere.
            .task {
                #if DEBUG
                guard SeerrDemo.screen == nil else { return }
                #endif
                SeerrSession.shared.plexTokenObserver = { token in
                    await WatchlistStore.shared.autoLinkAfterRequestsSignIn(
                        token: token, isAdministrator: SessionManager.shared.isAdministrator)
                }
                await SeerrSession.shared.restore()
            }
        }
        // The TV button and other backgrounding transitions leave `.active`
        // without the detail screen's `onDisappear` ever firing (it's a
        // `fullScreenCover`), so the theme song must be stopped here rather
        // than relying on the view hierarchy.
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                DetailAmbience.appDidBackground()
            }
            if newPhase == .active {
                Task { await PlaybackReportDelivery.shared.flush() }
            }
            // A player can remain presented while the network comes back. The
            // scene does not re-enter `.active` in that case, so the path
            // transition is the retry trigger.
        }
        .onChange(of: networkMonitor.isConnected) { _, isConnected in
            guard isConnected else { return }
            Task { await PlaybackReportDelivery.shared.flush() }
            RemoteControlCoordinator.shared.networkDidReconnect()
        }
        // The dashboard's Stop and Message reach this device over a socket
        // held open while signed in and in front (#723).
        .onChange(of: scenePhase, initial: true) { _, newPhase in
            RemoteControlCoordinator.shared.setForeground(newPhase != .background)
        }
        .onChange(of: sessionManager.remoteControlIdentity, initial: true) { _, identity in
            RemoteControlCoordinator.shared.setSession(isAuthenticated: identity != nil, identity: identity ?? "")
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var sessionManager: SessionManager

    // Destination resolved from a sashimi:// deep link (Top Shelf play/display actions)
    @State private var deepLinkDestination: DeepLinkDestination?
    // Link received while signed out — on a cold launch, onOpenURL usually
    // fires before the async session restore completes, so the link is
    // stashed here and replayed once authentication flips. Latest link wins,
    // including one that resolves at once (see DeepLinkInbox).
    @State private var deepLinkInbox = DeepLinkInbox()
    @State private var deepLinkTask: Task<Void, Never>?
    // Counts finished dismissals of the deep-link cover, so Home can take
    // focus back once the cover is fully gone (#725).
    @State private var deepLinkDismissals = 0
    // A sign-in or an alert after it is over the app: Home, rebuilt for the
    // new server under it, takes focus once it has gone, as after a deep link.
    @State private var promptIsCovering = false

    var body: some View {
        Group {
            if sessionManager.isAuthenticated {
                // Rebuild the entire tab hierarchy when the active server
                // changes or its connection credentials are edited — every
                // view model reloads against the current server.
                MainTabView(
                    deepLinkCovering: deepLinkDestination != nil || promptIsCovering,
                    deepLinkDismissals: deepLinkDismissals
                )
                // A Connect Plex the app was relaunched in the middle of; again
                // for each signed-in session (a server switch).
                .resumingPlexConnect(session: sessionManager.activeSessionIdentity)
                // The server's Sashimi Lists features and Requests address, again
                // for each signed-in session (a server switch).
                .task(id: sessionManager.activeSessionIdentity) { await SashimiListsFeatures.shared.refresh() }
                // The Watchlist and Wrapped for this user (Wrapped also on each return).
                .refreshingSessionStores(session: sessionManager.activeSessionIdentity)
                // Sashimi Wrapped, from the Home row or the Settings row. A
                // deep link that closed it presents once it has gone.
                .wrappedStoryCover(onDismiss: replayPendingDeepLink)
                .id(sessionManager.activeSessionIdentity)
                // Re-auth a saved server whose session expired, and a Plex
                // server that is no longer shared. Outside the id: signing in
                // changes the active server, and prompts rebuilt with the tabs
                // forget that the sign-in is still going away (#987).
                .serverPrompts(isCovering: $promptIsCovering)
                .onChange(of: promptIsCovering) { _, isCovering in
                    if !isCovering { coverHasClosed() }
                }
            } else {
                SignedOutRootView()
            }
        }
        .onOpenURL { url in
            handleDeepLink(url)
        }
        .onChange(of: sessionManager.isAuthenticated) { _, isAuthenticated in
            if isAuthenticated {
                replayPendingDeepLink()
            } else {
                // Signed out: a stashed link belongs to the old session, and
                // nothing deep-linked should stay presented over the login UI.
                deepLinkInbox.discard()
                deepLinkTask?.cancel()
                deepLinkDestination = nil
            }
        }
        .fullScreenCover(
            item: $deepLinkDestination,
            onDismiss: coverHasClosed,
            content: { TVDeepLinkDestinationView(destination: $0) }
        )
    }

    /// Home is told once nothing is over it: a prompt can close over a deep
    /// link, and the other way round.
    private func coverHasClosed() {
        if deepLinkDestination == nil, !promptIsCovering { deepLinkDismissals += 1 }
    }

    @MainActor
    private func handleDeepLink(_ url: URL) {
        guard let link = DeepLink(url: url) else {
            logger.debug("Ignoring a malformed deep link")
            return
        }
        // An open Wrapped story would block the deep-link cover: close it and
        // present from its onDismiss, once it has fully gone.
        let disposition = deepLinkInbox.receive(
            link,
            isAuthenticated: sessionManager.isAuthenticated,
            closeStoryForNavigation: { WrappedStore.shared.closeStoryForNavigation() }
        )
        switch disposition {
        case .stashed:
            logger.debug("Deferring deep link until it can be opened")
        case .resolve(let link):
            resolveDeepLink(link)
        }
    }

    @MainActor
    private func replayPendingDeepLink() {
        guard let link = deepLinkInbox.replay(isAuthenticated: sessionManager.isAuthenticated) else { return }
        resolveDeepLink(link)
    }

    @MainActor
    private func resolveDeepLink(_ link: DeepLink) {
        // Last tap wins: cancel any in-flight resolution so a slow earlier
        // fetch can't clobber this one after it completes.
        deepLinkTask?.cancel()
        deepLinkTask = Task {
            do {
                let serverID = sessionManager.activeServerId
                let client = serverID.flatMap { sessionManager.makeMediaClient(for: $0) } ?? sessionManager.currentClient
                let item = try await client.getItem(itemId: link.itemId)
                guard !Task.isCancelled else { return }
                let destination = await DeepLinkDestination.resolve(link.action, item: item, serverID: serverID) {
                    try await client.getLibraryViews()
                }
                guard !Task.isCancelled else { return }
                if case .notice(let message) = destination {
                    ToastManager.shared.show(message)
                } else {
                    deepLinkDestination = destination
                }
            } catch {
                guard !Task.isCancelled else { return }
                // The user explicitly tapped this item, so a silent failure
                // reads as a dead button — tell them.
                logger.error("Failed to load deep-linked item \(link.itemId, privacy: .public): \(error.localizedDescription)")
                ToastManager.shared.show(String(localized: "Couldn't open item"))
            }
        }
    }
}

struct MainTabView: View {
    @EnvironmentObject private var sessionManager: SessionManager
    /// A deep-linked player or detail, or a server prompt, is over everything.
    var deepLinkCovering = false
    /// Bumped each time that cover has finished closing.
    var deepLinkDismissals = 0

    // Which nav item currently holds focus; nil means focus is in content
    // (so the rail rests collapsed). Drives the pullout expansion.
    @FocusState private var focusedNav: NavID?
    @Namespace private var mainScope
    @Namespace private var railScope
    // Forces the focus engine to re-evaluate mainScope's default-focus target.
    // prefersDefaultFocus(in:) is only honored when a scope first gains focus
    // or when this action runs — clearing focusedNav or a directional beam that
    // misses the content does NOT trigger it on its own.
    @Environment(\.resetFocus) private var resetFocus
    @State private var selection: NavID = .home
    @State private var libraries: [JellyfinLibrary] = []
    /// Home's rows. MainTabView is rebuilt per session, so these are per
    /// server too.
    @StateObject private var homeViewModel = HomeViewModel()
    /// The card Home gives focus back to after another section.
    @StateObject private var homeReturn = HomeReturn()
    // The rail's order comes from here; HomeView owns the same singleton.
    @ObservedObject private var homeSettings = HomeScreenSettings.shared
    /// What the user took out of the rail (#753); the rail follows it live.
    @ObservedObject private var sideMenu = SideMenuSettings.shared
    /// Requests is in the rail while a Seerr account is connected (#845).
    @ObservedObject private var seerr = SeerrSession.shared
    /// The Watchlist is in the rail unless the server has none (#894).
    @ObservedObject private var watchlist = WatchlistStore.shared
    @State private var showServerSwitcher = false
    @ObservedObject private var serverSwitcher = ServerSwitcherModel.shared
    @State private var showAddServer = false
    // One-shot: the hero grabs focus once on cold launch (the rail otherwise
    // steals it while content is still loading). Also gates the edge guard so
    // it doesn't interfere with that initial focus resolution.
    @State private var didInitialHomeFocus = false
    /// Whether the hero handoff is still due, done, or waiting for a
    /// deep-link cover to close (#725).
    @State private var focusHandoff = HomeFocusHandoff()
    /// From a hero handoff until a card on Home has focus: focus that drifts
    /// into the rail without a press goes back to the hero.
    @State private var heroFocusPending = false
    @State private var heroFocusTask: Task<Void, Never>?
    /// Set the moment an arrow press lands while focus is in the rail. The
    /// hero handoff below reads it: a viewer who has started moving through the
    /// rail before the hero finished loading must not have focus yanked back.
    @State private var viewerNavigatedRail = false

    private let railWidth: CGFloat = 120
    private let panelWidth: CGFloat = 340

    private var expanded: Bool { focusedNav != nil }

    var body: some View {
        // The screen's full height, read once here: the section beside the
        // rail is pinned to it (see railSectionFrame).
        GeometryReader { screen in
            railRoot(screenHeight: screen.size.height)
        }
        .ignoresSafeArea()
    }

    private func railRoot(screenHeight: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            // Content sits to the right of the slim rail and never moves —
            // the expanded panel overlays it. Kept bright/unblurred so the
            // previewed section reads clearly as you roam the rail. It wins
            // initial focus (see RailSections) so the app opens with the rail
            // resting (collapsed), not auto-expanded onto Home.
            content(height: screenHeight)

            RailEdgeStrip(isLive: didInitialHomeFocus && !heroFocusPending && focusedNav == nil)
                .padding(.leading, railWidth)
                // Its own focus section so it competes on equal footing with
                // the rail's section for the leftward beam.
                .focusSection()

            sidebar
                .onMoveCommand { _ in viewerMovedInRail() }
        }
        .stationReminders()
        .ignoresSafeArea()
        .focusScope(mainScope)
        .onExitCommand(perform: exitCommandAction)
        .onChange(of: deepLinkCovering, initial: true) { _, covering in
            if covering { focusHandoff.coverPresented() }
        }
        // Back from a deep-linked player that opened over Home before the
        // hero had loaded: the handoff was held for this moment.
        .onChange(of: deepLinkDismissals) { _, _ in
            if focusHandoff.coverDismissed(onHome: selection == .home || selection == .avatar) || heroFocusPending {
                focusHero()
            } else if focusHandoff.isDone {
                didInitialHomeFocus = true
            }
        }
        // The hero was there before any row had a card to focus.
        .onReceive(homeReturn.firstCardAppeared) { if heroFocusPending, !focusHandoff.isCovered { focusHero() } }
        .task { await loadLibraries() }
        // Signed out of Seerr, or no longer an administrator, while on that
        // page: it has left the rail, so go Home.
        .onChange(of: navRows.map(\.id)) { _, ids in
            if [.requests, .dashboard].contains(selection), !ids.contains(selection) {
                selection = .home
            }
        }
        // Focus-driven: moving focus onto a nav item switches the content
        // behind the blur immediately — no click needed (Plex behavior).
        .onChange(of: focusedNav) { old, newValue in
            guard let newValue else { return }
            // The rail can take focus on its own just after a handoff (the
            // engine settling after a cover closes, or the rail claiming focus
            // while content loads); that is not the viewer's choice, so the
            // hero gets it back. A viewer's own press in the rail ends this.
            if heroFocusPending, !viewerNavigatedRail, homeReturn.hasCards {
                focusedNav = nil
                DispatchQueue.main.async { resetFocus(in: mainScope) }
                return
            }
            // Entering the rail from content: land on the CURRENT section's
            // row, not whatever geometry picked — otherwise focus-follows-
            // selection immediately switches the content underneath the user.
            // This includes landing on the avatar: it sits at the foot of the
            // rail and is what the engine reaches for on a low entry, and
            // leaving it there is how the rail "opens at the bottom".
            if old == nil {
                if newValue != selection { focusedNav = selection }
                return
            }
            // Moving within the rail: focus is selection. The avatar is the
            // one row that is not a destination.
            if newValue != .avatar { selection = newValue }
        }
    }

    private func loadLibraries() async {
        // Retried rather than silently swallowed. This runs once from .task, so
        // a single transient failure used to leave the sidebar with NO
        // libraries for the entire session -- and because it renders as a
        // plausible rail rather than an error, it reads as "my libraries are
        // gone from the server". Force-quitting was the only recovery.
        for attempt in 0..<3 {
            do {
                libraries = try await SessionManager.shared.currentClient.getLibraryViews()
                return
            } catch is CancellationError {
                return
            } catch {
                logger.error("Library rail load failed (attempt \(attempt + 1)): \(error.localizedDescription)")
                guard attempt < 2 else { break }
                try? await Task.sleep(for: .seconds(1 << attempt))
            }
        }
    }

    /// Home is what the rail falls back to for a library that has gone.
    private var showsHome: Bool {
        switch selection {
        case .home, .avatar: return true
        case .library(let id): return !libraries.contains { $0.id == id }
        case .finTV, .search, .lists, .requests, .dashboard, .watchlist, .settings: return false
        }
    }

    private func content(height: CGFloat) -> some View {
        RailSections(
            showsHome: showsHome,
            // The avatar's dialog and sheet are still the rail.
            railHasFocus: focusedNav != nil || showServerSwitcher || showAddServer,
            homeReturn: homeReturn,
            focusScope: mainScope,
            height: height,
            railWidth: railWidth
        ) {
            HomeView(focusNamespace: mainScope, onHeroReady: handleHeroReady, onFocusHomeDefault: focusHomeDefault,
                     deepLinkCovering: deepLinkCovering, isShown: showsHome, homeReturn: homeReturn, viewModel: homeViewModel)
        } section: {
            RailSectionView(selection: selection, libraries: libraries, focusNamespace: mainScope) { selection = .home }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 30) {
            // Sushi mark is always visible; the "Sashimi" wordmark unfolds
            // beside it only when the rail is pulled out.
            HStack(spacing: 14) {
                Image("SidebarLogoMark")
                    .resizable().scaledToFit()
                    .frame(width: expanded ? 76 : 56, height: expanded ? 76 : 56)
                if expanded {
                    Text("Sashimi")
                        .font(.system(size: 32, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: expanded ? .leading : .center)
            .frame(height: 76)

            // Balanced spacers put the logo at the top, avatar at the foot,
            // and the nav group vertically centered between them.
            Spacer(minLength: 16)

            // Deliberately NOT a ScrollView. Wrapping these buttons in one to
            // stop a long nav pushing the avatar off the foot made the rail
            // unusable: the scroll drags focus through every row it passes, and
            // because this rail is focus-driven — see onChange(of: focusedNav),
            // where focus IS selection — each row swept through swapped the
            // whole content view. Three key presses produced dozens of focus
            // changes on a real Apple TV and the selection landed wherever the
            // scroll animation stopped rather than where the viewer aimed.
            // If the nav ever does outgrow the rail, shrink it; do not scroll it.
            // RailNavStack does the shrinking: its gaps close up when the
            // libraries outnumber the screen. The priority lets it take its
            // full gaps before the spacers around it get anything.
            RailNavStack(data: navRows) { row in
                navButton(row.id, row.title, row.icon)
            }
            .layoutPriority(1)

            Spacer(minLength: 16)

            avatarButton

            // App version under the avatar (centered when collapsed)
            Text(Self.appVersion)
                .font(.system(size: RailVersionLabel.fontSize, weight: .medium))
                .foregroundStyle(.white.opacity(0.4))
                // One line at full size: collapsed, the label reaches into the
                // side padding instead of shrinking to the 56pt content column.
                .lineLimit(1).minimumScaleFactor(RailVersionLabel.minimumScale)
                .frame(maxWidth: .infinity, alignment: expanded ? .leading : .center)
                .padding(.horizontal, expanded ? 0 : -RailVersionLabel.collapsedOutset)
                .padding(.top, 4)
        }
        .padding(.vertical, 50)
        // Collapsed h-padding 32 (was 38) so the 56pt mark fits the 120pt rail.
        .padding(.leading, expanded ? 36 : 32)
        .padding(.trailing, expanded ? 28 : 32)
        .frame(width: expanded ? panelWidth : railWidth, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        // Dim the rail's contents when resting (not engaged); full on focus.
        // Applied before .background so only the foreground fades, not the rail.
        .opacity(expanded ? 1.0 : 0.68)
        .background {
            // Match the Home screen's vertical gradient so the rail reads as
            // part of the same surface, then fade the right edge into content.
            LinearGradient(
                colors: [SashimiTheme.background, Color.black],
                startPoint: .top, endPoint: .bottom
            )
            .overlay(
                LinearGradient(
                    colors: [Color.black.opacity(expanded ? 0.35 : 0.0), Color.clear],
                    startPoint: .leading, endPoint: .trailing
                )
            )
            .ignoresSafeArea()
        }
        // Hairline right edge so the rail reads as a defined strip (makes the
        // icon centering legible even when the content behind is dark).
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(width: 1)
                .ignoresSafeArea()
        }
        .animation(.easeInOut(duration: 0.28), value: expanded)
        // Scope so prefersDefaultFocus can steer entry to the current
        // section's row (the onChange snap is the deterministic fallback).
        .focusScope(railScope)
        .focusSection()
        // Right enters the content. Home/libraries fill the directional beam,
        // so the engine moves there itself and this closure never fires. Search
        // and Settings put their controls top/center — out of the beam from a
        // rail row — so the Right press falls through here; resetFocus then
        // lands on the content's prefersDefaultFocus target (search field /
        // Servers row) instead of leaving focus stranded in the rail.
        // Home is left alone once the press has moved focus onto one of its
        // cards: a reset would take it from the card `homeReturn` gives it to.
        .onMoveCommand { direction in
            if direction == .right, !(showsHome && focusedNav == nil) {
                resetFocus(in: mainScope)
            }
        }
    }

    private func navButton(_ id: NavID, _ title: String, _ icon: String) -> some View {
        Button {
            selection = id
        } label: {
            HStack(spacing: 20) {
                Image(systemName: icon)
                    .font(.system(size: 28, weight: .semibold))
                    .frame(width: 44)
                if expanded {
                    Text(title)
                        .font(.system(size: 25, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(navTint(id))
            .padding(.vertical, 11)
            .padding(.horizontal, expanded ? 16 : 0)
            .frame(maxWidth: .infinity, alignment: expanded ? .leading : .center)
            .background(Self.railFocusHighlight(focusedNav == id))
        }
        .buttonStyle(SidebarButtonStyle())
        .focused($focusedNav, equals: id)
        .prefersDefaultFocus(id == selection, in: railScope)
    }

    private func navTint(_ id: NavID) -> Color {
        if focusedNav == id { return .white }
        if selection == id { return Self.selectedTint }
        return .white.opacity(0.55)
    }

    private var avatarButton: some View {
        Button {
            showServerSwitcher = true
        } label: {
            HStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [SashimiTheme.accent, SashimiTheme.accent.opacity(0.6)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 52, height: 52)
                    if let imageURL = sessionManager.avatarURL {
                        LazyImage(url: imageURL) { state in
                            if let image = state.image {
                                image.resizable().scaledToFill()
                            } else {
                                Image(systemName: "person.fill").foregroundStyle(SashimiTheme.accentForeground)
                            }
                        }
                        .pipeline(SashimiImagePipeline.shared)
                        .frame(width: 52, height: 52)
                        .clipShape(Circle())
                    } else {
                        Image(systemName: "person.fill").foregroundStyle(SashimiTheme.accentForeground)
                    }
                }
                .frame(width: 44)
                if expanded {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sessionManager.currentUserName ?? String(localized: "Account"))
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("Switch server")
                            .font(.system(size: 17))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .fixedSize()
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, expanded ? 12 : 0)
            .frame(maxWidth: .infinity, alignment: expanded ? .leading : .center)
            .background(Self.railFocusHighlight(focusedNav == .avatar))
        }
        .buttonStyle(SidebarButtonStyle())
        .focused($focusedNav, equals: .avatar)
        .confirmationDialog("Switch Server", isPresented: $showServerSwitcher, titleVisibility: .visible) {
            ServerSwitcherActions(switcher: serverSwitcher) { showAddServer = true }
        }
        .onChange(of: showServerSwitcher) { _, isOpen in
            // The Plex account's unsaved servers, asked for as it opens.
            if isOpen { Task { await serverSwitcher.refresh() } }
        }
        // An open dialog isn't reliably rebuilt when plex.tv answers, so the
        // rows are fetched before it opens: after launch, and on focus.
        .task { await serverSwitcher.warmAfterLaunch() }
        .onChange(of: focusedNav) { _, nav in
            if nav == .avatar { Task { await serverSwitcher.warm() } }
        }
        .serverSwitcherFailureAlert(serverSwitcher)
        .fullScreenCover(isPresented: $showAddServer) {
            AddServerSheet()
        }
    }

    /// Menu/back button handling. Returns nil on Home so the press propagates
    /// to the system (suspends the app). The previous exit(0) flow is Apple-
    /// prohibited — see issue #174.
    private var exitCommandAction: (() -> Void)? {
        selection == .home ? nil : { selection = .home }
    }
}

// The cold-start hero handoff (#725: held while a deep link covers Home).
extension MainTabView {
    /// Cold-launch focus fix: the rail grabs focus while the hero is still
    /// loading, so once the hero has content, drop rail focus and let the
    /// hero (the mainScope default-focus target) take it. Runs once; the edge
    /// guard is armed a beat later so it can't interfere with this handoff.
    private func handleHeroReady() {
        // The hero can arrive seconds after launch, and the selection alone
        // cannot tell "parked on Home since launch" from "entered the rail and
        // is about to move": both read selection == .home. An arrow press in
        // the rail can. Seen on a real Apple TV: open the rail during launch
        // and this reset pulled focus back to the hero mid-navigation. And a
        // deep-linked player covering Home holds the handoff until it closes
        // (HomeFocusHandoff, #725).
        guard !didInitialHomeFocus else { return }
        let onHome = selection == .home || selection == .avatar
        guard focusHandoff.heroReady(onHome: onHome, viewerNavigatedRail: viewerNavigatedRail) else {
            if focusHandoff.isDone { didInitialHomeFocus = true }
            return
        }
        focusHero()
    }

    /// "Hide Wrapped" removed the focused Wrapped row: Home's default takes focus
    /// through the same rail-drift guard as the launch handoff. A rail press
    /// earlier in the session must not switch that guard off.
    private func focusHomeDefault() {
        viewerNavigatedRail = false
        focusHero()
    }

    /// Hands focus from wherever the engine parked it to the hero, the
    /// mainScope default-focus target, then arms the edge guard once a card
    /// has it, so that it can't interfere with this handoff.
    private func focusHero() {
        heroFocusPending = true
        heroFocusTask?.cancel()
        // Nothing to focus yet: again with the first card (`firstCardAppeared`).
        guard homeReturn.hasCards else { return }
        heroFocusTask = Task {
            // A reset is lost while an alert over Home is still closing, and
            // nothing tells when that is over. Twelve seconds at most.
            for _ in 0..<20 {
                focusedNav = nil
                // Clearing focusedNav drops the rail button but the engine keeps focus
                // parked on the rail — it never re-evaluates the mainScope default. Kick
                // it (next runloop, so the hero is in the tree) so the hero, the
                // mainScope prefersDefaultFocus target, actually claims focus.
                DispatchQueue.main.async { resetFocus(in: mainScope) }
                try? await Task.sleep(for: .milliseconds(600))
                // A cover: `deepLinkDismissals` goes on from here.
                if Task.isCancelled || focusHandoff.isCovered { return }
                if homeReturn.focusedCard != nil { break }
            }
            heroFocusPending = false
            didInitialHomeFocus = true
        }
    }

    /// Focus is the viewer's from here: a card that loads later must not take it.
    private func viewerMovedInRail() {
        viewerNavigatedRail = true
        guard heroFocusPending else { return }
        heroFocusTask?.cancel()
        heroFocusPending = false
        didInitialHomeFocus = true
    }
}

// MARK: - Rail contents

/// What the rail lists; the rule itself is in RailNavRows.swift.
private extension MainTabView {
    var navRows: [NavRow] {
        Self.navRows(
            rowConfigs: homeSettings.rowConfigs,
            libraries: libraries,
            hidden: sideMenu.hidden,
            savedOrder: homeSettings.sideMenuOrder,
            available: RailOrder.conditionalDestinations(seerr: seerr.state, canViewDashboard: sessionManager.canViewServerDashboard, hasWatchlist: RailOrder.hasWatchlist(watchlist.availability), capabilities: sessionManager.activeCapabilities),
            capabilities: sessionManager.activeCapabilities)
    }
}
