import CoreSpotlight
import SwiftUI
import SwiftData
import UIKit

class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        DownloadManager.shared.setBackgroundCompletionHandler(completionHandler)
    }
}

@main
struct SashimiMobileApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var sessionManager = SessionManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var networkMonitor = NetworkMonitor.shared

    let modelContainer: ModelContainer

    init() {
        let container: ModelContainer
        do {
            container = try ModelContainer(for: DownloadedItem.self, DownloadedSubtitle.self)
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }
        self.modelContainer = container
        DownloadManager.shared.setModelContainer(container)
        KeepNextEpisodesService.shared.start()
        SashimiImagePipeline.configureCaches()
        SashimiImagePipeline.install()
        SashimiImagePipeline.resetCachesIfNeeded()
        SettingsSyncService.shared.startApp(layout: HomeRowsSettingsSync(), sideMenu: SideMenuSettingsSync())
#if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            SashimiAppShortcuts.updateAppShortcutParameters()
        }
#endif
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if let screen = SeerrDemo.screen {
                    MobileSeerrDemoRoot(screen: screen)
                } else if let wrapped = WrappedDemo.fixture.flatMap(WrappedDemo.wrapped) {
                    MobileWrappedDemoRoot(wrapped: wrapped)
                } else {
                    ContentView()
                }
                #else
                ContentView()
                #endif
            }
            .environmentObject(sessionManager)
            .mobileStationReminders()
            .macWindowConfiguration()
            // Text follows the person's size (#943) up to the first
            // accessibility size; past it, fixed-width card rows break apart.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .modelContainer(modelContainer)
        // The Mac menu bar (and the iPad's keyboard shortcut overlay).
        .commands {
            SashimiCommands(center: AppCommandCenter.shared)
        }
        // Mirrors SashimiApp (tvOS): background/lock is a scene-phase change,
        // not a view teardown, so the theme has to be stopped from here
        // rather than relying on a detail screen's `onDisappear`.
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                DetailAmbience.appDidBackground()
            }
            if newPhase == .active {
                Task { await PlaybackReportDelivery.shared.flush() }
                if #available(iOS 18.0, *) {
                    SashimiMediaSpotlightIndexer.shared.refresh()
                }
            }
        }
        // The dashboard's Stop and Message reach this device over a socket
        // held open while signed in and in front (#723).
        .onChange(of: scenePhase, initial: true) { _, newPhase in
            RemoteControlCoordinator.shared.setForeground(newPhase != .background)
        }
        .onChange(of: sessionManager.remoteControlIdentity, initial: true) { _, identity in
            RemoteControlCoordinator.shared.setSession(isAuthenticated: identity != nil, identity: identity ?? "")
        }
        .onChange(of: networkMonitor.isConnected) { _, isConnected in
            guard isConnected else { return }
            RemoteControlCoordinator.shared.networkDidReconnect()
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var sessionManager: SessionManager
    @Environment(\.scenePhase) private var scenePhase

    // sashimi:// deep links (play/{id}, item/{id}) — mirrors the tvOS handler.
    // Links arriving before session restore completes are stashed and replayed
    // once authentication flips; latest link wins.
    @State private var deepLinkDestination: DeepLinkDestination?
    @State private var pendingDeepLink: DeepLink?
    @State private var deepLinkTask: Task<Void, Never>?
    @ObservedObject private var intentCoordinator = SashimiIntentCoordinator.shared
    @State private var intentSearchRequest: SashimiIntentCoordinator.SearchRequest?
    @State private var intentMediaEntity: SashimiMediaEntity?
    @State private var intentPlaybackEntity: SashimiMediaEntity?
    @ObservedObject private var networkMonitor = NetworkMonitor.shared
    /// A poster context menu's Play / Add to Channel.
    @ObservedObject private var itemActions = ItemActionRouter.shared
    /// Runs a context menu's bulk episode download (#744).
    @StateObject private var episodeDownloadFlow = BulkDownloadFlow()
    /// Opened from the Home row or the Settings row.
    @ObservedObject private var wrappedStore = WrappedStore.shared

    // Pick the layout by DEVICE TYPE (stable), not horizontalSizeClass (transient).
    // The size class flips .compact -> .regular when an iPhone Plus/Pro Max rotates
    // to landscape, which would swap the entire root view (PhoneTabView <-> the iPad
    // layout) and tear down its subtree — dismissing an active fullScreenCover video
    // player. A phone stays on the phone UI in landscape; iPad always uses the iPad UI.
    private var isPad: Bool {
        MobileLayoutIdiom.usesPadLayout
    }

    var body: some View {
        Group {
            if sessionManager.isAuthenticated {
                // Rebuild the navigation hierarchy when the active server
                // changes so every view reloads against the new server.
                Group {
                    if isPad {
                        MainNavigationView(
                            searchRequest: intentSearchRequest,
                            onSearchRequestConsumed: consumeIntentSearchRequest
                        )
                    } else {
                        PhoneTabView(
                            searchRequest: intentSearchRequest,
                            onSearchRequestConsumed: consumeIntentSearchRequest
                        )
                    }
                }
                // A Connect Plex the app was killed in the middle of, in its
                // own task so it never holds up the download sync below.
                .resumingPlexConnect(session: sessionManager.activeSessionIdentity)
                // The server's Sashimi Lists features and Requests address, again
                // for each signed-in session (a server switch).
                .task(id: sessionManager.activeSessionIdentity) { await SashimiListsFeatures.shared.refresh() }
                // The Watchlist and Wrapped for this user (Wrapped also on each return).
                .refreshingSessionStores(session: sessionManager.activeSessionIdentity)
                // Sashimi Wrapped. The store keeps the year fixed while open,
                // and a sign-out or switch closes it. A deep link, App Intent or
                // Spotlight result that closed it presents once it has gone.
                .fullScreenCover(
                    isPresented: $wrappedStore.isStoryPresented,
                    onDismiss: {
                        replayPendingDeepLink()
                        handleIntentRoute(intentCoordinator.route)
                    },
                    content: {
                        if let wrapped = wrappedStore.storyWrapped {
                            MobileWrappedStoryView(wrapped: wrapped) { wrappedStore.isStoryPresented = false }
                        }
                    }
                )
                .id(sessionManager.activeSessionIdentity)
                // The one owner of Switch Server's "couldn't add" alert: the
                // account menus and Settings › Servers all pick from here.
                .serverSwitcherFailureAlert(ServerSwitcherModel.shared)
                .task {
                    // Re-runs on a server switch (the id above), which starts
                    // the verdict over for the new server.
                    networkMonitor.startServerProbing {
                        await JellyfinClient.shared.probeReachability()
                    }
                    await DownloadManager.shared.syncPendingProgress()
                    await DownloadManager.shared.backfillAllSubtitles()
                }
                // Re-auth a saved server whose session expired: tapping it in
                // the switcher raises reauthServer; present a prefilled login.
                .sheet(item: $sessionManager.reauthServer) { server in
                    NavigationStack {
                        MobileAuthView(
                            onCancel: { sessionManager.reauthServer = nil },
                            onComplete: { sessionManager.reauthServer = nil },
                            prefillServerURL: server.url,
                            prefillUsername: server.username
                        )
                        .navigationBarTitleDisplayMode(.inline)
                    }
                    .onDisappear {
                        Task { await sessionManager.restoreActiveClient() }
                    }
                    .dismissesOnOutsideTap()
                }
            } else {
                NavigationStack {
                    MobileAuthView(
                        prefillServerURL: sessionManager.reauthServer?.url,
                        prefillUsername: sessionManager.reauthServer?.username
                    )
                    .id(sessionManager.reauthServer?.id)
                }
            }
        }
        .task {
            // A saved Seerr session is checked once at launch; without one,
            // nothing about requests shows anywhere.
            Task {
                #if DEBUG
                guard SeerrDemo.screen == nil else { return }
                #endif
                SeerrSession.shared.plexTokenObserver = { token in await WatchlistStore.shared.autoLink(token: token) }
                await SeerrSession.shared.restore()
            }
            // The app's own launch: the last active server, and an App
            // Intent that runs later leaves this session alone (#958).
            await sessionManager.restoreSessionForApp()
            // Switch Server's Plex rows, ready before the menu first opens.
            Task { await ServerSwitcherModel.shared.warmAfterLaunch() }
            if #available(iOS 18.0, *) {
                SashimiMediaSpotlightIndexer.shared.refresh()
            }
        }
        .onOpenURL { url in
            handleDeepLink(url)
        }
        // Before iOS 27 a Spotlight tap arrives as a user activity, not through
        // SashimiOpenMediaIntent, and used to just open Home (#411).
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            guard let entityID = SashimiSpotlightActivity.entityID(from: activity.userInfo) else { return }
            Task {
                guard let entity = try? await SashimiMediaEntityQuery().entities(for: [entityID]).first else { return }
                intentCoordinator.requestOpen(entity: entity)
            }
        }
        .onChange(of: sessionManager.isAuthenticated) { _, isAuthenticated in
            if isAuthenticated {
                if #available(iOS 18.0, *) {
                    SashimiMediaSpotlightIndexer.shared.refresh()
                }
                replayPendingDeepLink()
                handleIntentRoute(intentCoordinator.route)
            } else {
                if #available(iOS 18.0, *) {
                    SashimiMediaSpotlightIndexer.shared.clear()
                }
                intentCoordinator.discardPendingRoute()
                pendingDeepLink = nil
                deepLinkTask?.cancel()
                deepLinkDestination = nil
            }
        }
        .onChange(of: sessionManager.servers) { _, _ in
            if #available(iOS 18.0, *) {
                SashimiMediaSpotlightIndexer.shared.refresh()
            }
        }
        .onChange(of: intentCoordinator.route) { _, route in
            handleIntentRoute(route)
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            // The server may have come or gone while the app was away.
            networkMonitor.requestProbe()
            Task { await PlaybackReportDelivery.shared.flush() }
            // Downloads queued before the screen locked can finish without
            // their subtitles; fetch what they miss while we're in front.
            Task { await DownloadManager.shared.backfillAllSubtitles() }
            // Siri or Shortcuts may have written a route while Sashimi was
            // inactive in another process. Refresh before handling the active
            // scene so card taps work without requiring a cold launch.
            intentCoordinator.reloadPersistedRoute()
            handleIntentRoute(intentCoordinator.route)
        }
        // Back online (network regained, or the server answering again):
        // deliver what was saved offline. The offline screens refresh as the
        // sync clears each item's pending flag.
        .onChange(of: networkMonitor.isOnline) { _, isOnline in
            guard isOnline else { return }
            Task { await PlaybackReportDelivery.shared.flush() }
            Task { await DownloadManager.shared.syncPendingProgress() }
        }
        .onChange(of: intentPlaybackEntity) { oldEntity, newEntity in
            guard newEntity == nil, let oldEntity else { return }
            // SwiftUI may clear the binding before invoking fullScreenCover's
            // onDismiss closure. Consume a still-pending handoff in either
            // ordering so a user-cancelled cold launch is not re-presented.
            intentCoordinator.cancelPlayback(for: oldEntity)
        }
        .onAppear {
            // An App Intent may finish while the app scene is still mounting;
            // process a route that already exists when ContentView appears.
            intentCoordinator.reloadPersistedRoute()
            handleIntentRoute(intentCoordinator.route)
        }
        .onChange(of: itemActions.playItem?.id) { _, _ in
            guard let item = itemActions.playItem else { return }
            itemActions.playItem = nil
            deepLinkDestination = .play(item, serverID: sessionManager.activeServerId)
        }
        .onChange(of: itemActions.episodeDownload?.id) { _, _ in
            guard let request = itemActions.episodeDownload else { return }
            itemActions.episodeDownload = nil
            episodeDownloadFlow.serverID = nil
            switch request.action {
            case .scope(let scope): episodeDownloadFlow.begin(scope, for: request.episode)
            case .keepNext(let count):
                if let seriesId = request.episode.seriesId { episodeDownloadFlow.setKeepNext(count, seriesId: seriesId) }
            }
        }
        .bulkDownloadDialogs(episodeDownloadFlow)
        .sheet(item: $itemActions.channelTarget) { target in
            MobileAddToChannelSheet(target: target)
                .dismissesOnOutsideTap()
        }
        .fullScreenCover(item: $deepLinkDestination) { destination in
            switch destination {
            case .play(let item, let serverID):
                MobilePlayerView(item: item, serverID: serverID)
            case .detail(let item):
                NavigationStack {
                    AdaptiveDetailView(item: item)
                        // Modal root has no back button and fullScreenCover has
                        // no swipe-to-dismiss — without this the user is stuck.
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Done") { deepLinkDestination = nil }
                            }
                        }
                }
            }
        }
        .fullScreenCover(
            item: $intentMediaEntity,
            onDismiss: { intentMediaEntity = nil },
            content: { entity in
                NavigationStack {
                    SashimiIntentMediaDestinationView(entity: entity)
                }
            }
        )
        .fullScreenCover(
            item: $intentPlaybackEntity,
            onDismiss: {
                if let entity = intentPlaybackEntity {
                    intentCoordinator.cancelPlayback(for: entity)
                }
                intentPlaybackEntity = nil
            },
            content: { entity in
                NavigationStack {
                    SashimiIntentPlaybackDestinationView(entity: entity)
                }
            }
        )
    }

    @MainActor
    private func handleIntentRoute(_ route: SashimiIntentCoordinator.Route?) {
        guard sessionManager.isAuthenticated, let route else { return }
        // An open Wrapped story would block the intent's cover. Close it; its
        // onDismiss runs this again with the route, which is still pending.
        if wrappedStore.closeStoryForNavigation() { return }

        switch route {
        case .search(let request):
            intentSearchRequest = request
        case .open(let request):
            presentIntentMediaEntity(request.entity)
            intentCoordinator.consume(route)
        case .play(let request):
            intentPlaybackEntity = request.entity
        }
    }

    @MainActor
    private func presentIntentMediaEntity(_ entity: SashimiMediaEntity) {
        guard intentMediaEntity?.id != entity.id else { return }
        guard intentMediaEntity != nil else {
            intentMediaEntity = entity
            return
        }

        // A second card tap can arrive while the first intent cover is still
        // presented. Reset the item for one run-loop turn so fullScreenCover
        // replaces the old detail route instead of keeping stale content.
        intentMediaEntity = nil
        Task { @MainActor in
            await Task.yield()
            intentMediaEntity = entity
        }
    }

    @MainActor
    private func consumeIntentSearchRequest(_ id: UUID) {
        guard intentSearchRequest?.id == id else { return }
        intentSearchRequest = nil
        intentCoordinator.consumeSearchRequest(id: id)
    }

    @MainActor
    private func handleDeepLink(_ url: URL) {
        guard let link = DeepLink(url: url) else { return }
        guard sessionManager.isAuthenticated else {
            pendingDeepLink = link
            return
        }
        // An open Wrapped story would block the deep-link cover: close it and
        // present from its onDismiss, once it has fully gone.
        if wrappedStore.closeStoryForNavigation() {
            pendingDeepLink = link
            return
        }
        resolveDeepLink(link)
    }

    @MainActor
    private func replayPendingDeepLink() {
        guard sessionManager.isAuthenticated, let link = pendingDeepLink else { return }
        pendingDeepLink = nil
        resolveDeepLink(link)
    }

    @MainActor
    private func resolveDeepLink(_ link: DeepLink) {
        // Last link wins: cancel any in-flight resolution.
        deepLinkTask?.cancel()
        deepLinkTask = Task {
            let serverID = sessionManager.activeServerId
            let client = serverID.flatMap { sessionManager.makeClient(for: $0) } ?? JellyfinClient.shared
            guard let item = try? await client.getItem(itemId: link.itemId),
                  !Task.isCancelled else { return }
            switch link.action {
            case .play:
                deepLinkDestination = .play(item, serverID: serverID)
            case .item:
                deepLinkDestination = .detail(item)
            }
        }
    }
}
