import SwiftUI
import AVKit

extension Notification.Name {
    static let playbackDidStop = Notification.Name("playbackDidStop")
}

// MARK: - Mobile Player View

// Player controls, handoff callbacks, and teardown stay together at this
// presentation boundary so a dismissal can await the same view-model session.
struct MobilePlayerView: View {
    let item: BaseItemDto
    var serverID: String?
    var startFromBeginning: Bool = false
    /// Set when this playback is a channel rather than a chosen item. The view
    /// model then reports no watch state and rolls to the next programme.
    var channelContext: ChannelPlaybackContext?
    var onPlaybackReady: (() -> Void)?
    var onPlaybackFailed: (() -> Void)?
    @StateObject private var viewModel: PlayerViewModel
    @ObservedObject private var playbackSettings = PlaybackSettings.shared
    @ObservedObject private var viewModes = VideoViewModeStore.shared
    @StateObject private var pictureInPicture: PictureInPictureModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var showCustomOverlay = true
    @State private var hideTask: Task<Void, Never>?
    @State private var isScrubbing = false
    /// A Mac menu is open (a pill's picker or the menu bar): the controls
    /// stay until it closes (#807). Set by `PlayerPointerHiding`.
    @State private var menuOpen = false
    /// iPhone and iPad: whether a pill's menu (or anything else) is presented
    /// over the player, asked when the idle timer fires (#807).
    @State private var presentationProbe = PlayerPresentationProbe()
    @State private var playbackSpeed: Float = 1.0
    @State private var handoffAcknowledged = false
    /// Bumped by "Try Again". The load is the view's `.task`, keyed on this,
    /// so a retry is cancelled with the view exactly like the first load.
    @State private var loadAttempt = 0
    /// Downloaded items that played to their end. Acted on (Delete downloads
    /// after watching) only once the player is gone, never mid-playback.
    @State private var finishedDownloadItemIDs: [String] = []
    /// The Mac window's full-screen state, for the player's full-screen pill.
    @State private var isFullScreen = false
    /// The downloaded item whose position was saved last, i.e. the one on
    /// screen when the player closed. Past the watched line it counts as
    /// finished for Delete downloads after watching, credits or not.
    @State private var stoppedDownload: StoppedDownload?

    init(
        item: BaseItemDto,
        serverID: String? = nil,
        startFromBeginning: Bool = false,
        channelContext: ChannelPlaybackContext? = nil,
        viewModel: PlayerViewModel? = nil,
        pictureInPicture: PictureInPictureModel? = nil,
        onPlaybackReady: (() -> Void)? = nil,
        onPlaybackFailed: (() -> Void)? = nil
    ) {
        self.item = item
        self.serverID = serverID
        self.startFromBeginning = startFromBeginning
        self.channelContext = channelContext
        self.onPlaybackReady = onPlaybackReady
        self.onPlaybackFailed = onPlaybackFailed
        _viewModel = StateObject(wrappedValue: viewModel ?? PlayerViewModel(
            serverID: serverID,
            channelContext: channelContext
        ))
        _pictureInPicture = StateObject(wrappedValue: pictureInPicture ?? PictureInPictureModel())
    }

    private var localFileURL: URL? {
        DownloadManager.shared.localVideoURL(for: item.id, serverID: serverID)
    }

    /// The view model's resolved item is the source of truth after a
    /// transition. The initializer item is only the entry point (and may be a
    /// Series/Season container that resolves to an episode).
    private var displayedItem: BaseItemDto {
        viewModel.currentItem ?? item
    }

    private var usesEpisodeTransportControls: Bool {
        viewModel.transitionState.usesEpisodeTransportControls(
            isEnabled: playbackSettings.showEpisodeNavigationControls
        )
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
                .background(PlayerPresentationProbeAnchor(probe: presentationProbe))

            // A break between slots on a channel covers everything, loading included.
            if let card = viewModel.upNext {
                MobileBreakCard(card: card) { closePlayer() }
                    .zIndex(10)
            }

            if let player = viewModel.player {
                // The picture only: every control is the app's own overlay.
                PlayerSurface(
                    player: player,
                    videoGravity: viewModes.activeMode.videoGravity,
                    pictureInPicture: pictureInPicture
                )
                    .ignoresSafeArea()

                // App-rendered VTT subtitles (same pipeline as tvOS, phone sizing)
                SubtitleOverlay(manager: viewModel.subtitleManager, fontSize: 17, bottomPadding: 48)

                if let upNext = viewModel.episodeUpNext {
                    upNextScreen(upNext)
                        .transition(.opacity)
                } else {
                    overlay
                }

                if !viewModel.isLoading, let notice = viewModel.playbackNotice {
                    PlaybackNoticeBanner(text: notice)
                }

                if let banner = viewModel.stationBanner {
                    VStack {
                        Spacer()
                        MobileStationBannerView(banner: banner)
                            .padding(.horizontal, 16)
                            .padding(.bottom, showCustomOverlay ? 170 : 24)
                            .task(id: banner.id) {
                                try? await Task.sleep(for: Announcement.visibleFor(.seconds(6)))
                                guard !Task.isCancelled else { return }
                                viewModel.dismissStationBanner(banner.id)
                            }
                    }
                    .allowsHitTesting(false)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            } else {
                MobilePlayerLoadingView(
                    viewModel: viewModel,
                    onRetry: localFileURL == nil ? { loadAttempt += 1 } : nil,
                    onClose: {
                        viewModel.player?.pause()
                        saveOfflinePositionIfNeeded()
                        viewModel.beginStop(reason: .userStop)
                        dismiss()
                    }
                )
            }
        }
        .animation(.easeInOut(duration: 0.3), value: viewModel.playbackNotice)
        .animation(.easeInOut(duration: 0.4), value: viewModel.episodeUpNext == nil)
        .navigationBarHidden(true)
        // The top band carries its own clock, so the system status bar stays
        // hidden for the whole time the player is up, controls or not.
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .task(id: loadAttempt) {
            // The load bounds itself (PlaybackLoadPolicy): it fails only once
            // the server has gone quiet, not five seconds in while the
            // requests are still being answered (#594).
            if localFileURL == nil {
                await viewModel.loadMedia(item: item, startFromBeginning: startFromBeginning, localFileURL: nil)
                await viewModel.announceStation()
            } else {
                // A download rolls into the next downloaded episode of its
                // show, with the same Up Next / end card as online.
                viewModel.offlineEpisodeSource = DownloadedEpisodeSource(serverID: serverID, userID: viewModel.userID)
                let timeline = DownloadManager.shared.offlineTimeline(for: item, serverID: serverID)
                await viewModel.loadMedia(
                    item: timeline.item,
                    startFromBeginning: startFromBeginning,
                    localFileURL: localFileURL,
                    offlineSubtitles: DownloadManager.shared.offlineSubtitles(for: item.id, serverID: serverID),
                    offlinePictures: timeline.pictures
                )
                // For offline content, apply locally-saved position if newer than server data.
                // Goes through the view model rather than seeking directly: the
                // resume position is applied when the item reports .readyToPlay,
                // so a seek issued here would be overwritten a moment later.
                if viewModel.currentItem?.id == item.id,
                   let ticks = OfflinePlaybackRules.resumeTicks(
                       local: DownloadManager.shared.offlinePlaybackPosition(for: item.id, serverID: serverID),
                       server: item.userData?.playbackPositionTicks,
                       runTimeTicks: item.runTimeTicks, startsFromBeginning: startFromBeginning) {
                    viewModel.overrideResumePosition(ticks: ticks)
                }
            }
            acknowledgePlaybackHandoff()
            // Populate the audio/subtitle menus (tvOS does this on player appear;
            // without it both lists stay empty and subtitles can never be enabled)
            viewModel.loadAllTracks()
            await viewModel.refreshStreamInfo()
            scheduleAutoHide()
            // A download that lost its subtitles (fetched after the video,
            // and cut off when the app was suspended) gets them now if the
            // server is reachable, and the menu fills in.
            if localFileURL != nil,
               let subtitles = await DownloadManager.shared.backfillSubtitles(itemId: item.id, serverID: serverID),
               // It can take a while: another title may be playing by now.
               !Task.isCancelled, viewModel.currentItem?.id == item.id {
                viewModel.offlineSubtitles = subtitles
                viewModel.loadSubtitleTracks()
            }
        }
        // Live channels keep the screen on through Up Next breaks (see
        // keepsScreenAwake); the system default returns when the player goes.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = viewModel.keepsScreenAwake }
        // Menu bar / keyboard commands.
        .modifier(PlayerCommandBinding(viewModel: viewModel, perform: handleCommand))
        // The Mac's mouse-move reveal, and the pointer hiding with the
        // controls during playback (#799).
        .modifier(PlayerPointerHiding(
            player: viewModel.player,
            controlsVisible: isPlayerChromeVisible,
            menuOpen: $menuOpen,
            reveal: revealControls
        ))
        .modifier(PlayerVoiceOver(viewModel: viewModel, onClose: { handleCommand(.escape) }, revealControls: revealControls))
        .onChange(of: menuOpen) { _, open in
            switch PlayerControlsAutoHide.transition(menuOpen: open) {
            case .stopTimer: hideTask?.cancel()
            case .revealAndRestartTimer: revealControls()
            }
        }
        // Entering or leaving full screen resizes the window, whichever way
        // it was asked for; the pill's icon follows.
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in refreshFullScreenState() }
        .onChange(of: viewModel.keepsScreenAwake) { _, awake in
            UIApplication.shared.isIdleTimerDisabled = awake
        }
        .onDisappear { playerDidDisappear() }
        .onChange(of: scenePhase) { _, newPhase in sceneDidChange(to: newPhase) }
        // The .task above runs once. It does not re-run when changeQuality
        // rebuilds the player or when auto-play-next swaps in the next episode,
        // so the menus kept describing the PREVIOUS asset -- and since stream
        // indexes are not stable across media sources, picking a subtitle from
        // a stale menu fetched the wrong track entirely.
        .onChange(of: viewModel.currentItem?.id) { _, _ in
            viewModel.loadAllTracks()
        }
        .onChange(of: viewModel.tracksVersion) { _, _ in
            viewModel.loadAllTracks()
        }
        .onChange(of: viewModel.transitionState) { _, state in
            // Episode navigation is an action bar, not transient transport
            // chrome when the user opts into persistent controls. Otherwise
            // preserve the original transient overlay behavior.
            guard playbackSettings.showEpisodeNavigationControls,
                  state.endCard == nil,
                  state.isEpisodeNavigationAvailable else { return }
            showCustomOverlay = true
            scheduleAutoHide()
        }
        .onChange(of: playbackSettings.showEpisodeNavigationControls) { _, enabled in
            if enabled, viewModel.transitionState.isEpisodeNavigationAvailable {
                showCustomOverlay = true
                scheduleAutoHide()
            } else {
                scheduleAutoHide()
            }
        }
        .onChange(of: viewModel.finishedItemIDs) { _, finished in
            // Captured as each item ends: the item is cleared when playback is
            // torn down. Offline autoplay can finish several downloads in one
            // sitting (through Up Next or straight on in Picture in Picture),
            // so every one is remembered, once.
            guard localFileURL != nil else { return }
            for itemID in finished where !finishedDownloadItemIDs.contains(itemID) {
                finishedDownloadItemIDs.append(itemID)
            }
        }
        // The server dashboard's Stop: leave exactly as the close button
        // does, offline position included (#723).
        .onReceive(NotificationCenter.default.publisher(for: .remotePlaybackStopRequested)) { _ in
            closePlayer(reason: .remoteStop)
        }
        .onChange(of: viewModel.playbackEnded) { _, ended in
            // The view model shows the Up Next card whenever there is anything
            // to offer. Offline with no further download there is none (the
            // series may well go on), so the player closes as before.
            if ended && viewModel.episodeUpNext == nil {
                dismiss()
            }
        }
        .onChange(of: pictureInPicture.isActive) { _, active in
            viewModel.isPictureInPictureActive = active
            if !active { pictureInPictureDidEnd() }
        }
        // The delivery chip is refreshed each time the controls come up (the
        // transcode session may register or change after playback starts).
        .onChange(of: showCustomOverlay) { _, visible in
            guard visible else { return }
            Task { await viewModel.refreshStreamInfo() }
        }
        .onChange(of: viewModel.isPlayerReady) { _, _ in
            acknowledgePlaybackHandoff()
        }
        .onChange(of: viewModel.errorMessage) { _, message in
            guard message != nil else { return }
            acknowledgePlaybackHandoff()
        }
    }

    private func acknowledgePlaybackHandoff() {
        guard !handoffAcknowledged else { return }
        if viewModel.isPlayerReady {
            handoffAcknowledged = true
            onPlaybackReady?()
        } else if viewModel.errorMessage != nil {
            handoffAcknowledged = true
            onPlaybackFailed?()
        }
    }

    // MARK: - Up Next

    private func upNextScreen(_ upNext: EpisodeUpNext) -> some View {
        EpisodeUpNextScreen(
            upNext: upNext,
            imageURLs: { item, role in upNextImageURLs(for: item, role: role, offline: upNext.isOffline) },
            serverID: serverID,
            onPlay: { Task { await viewModel.playUpNextEpisode() } },
            onSkip: { viewModel.skipUpNextEpisode() },
            onCancel: { viewModel.cancelUpNext() },
            onReplay: { Task { await viewModel.replayCurrentItem() } },
            onDone: { closePlayer() }
        )
    }

    /// A download's own artwork first (no server needed), then the server's.
    private func upNextImageURLs(for item: BaseItemDto, role: EpisodeUpNextImageRole, offline: Bool) -> [URL] {
        var urls: [URL] = []
        if offline {
            switch role {
            case .thumbnail:
                urls += [OfflineImageHelper.thumbnailURL(for: item.id, serverID: serverID)].compactMap { $0 }
            case .backdrop:
                urls += [
                    OfflineImageHelper.backdropURL(for: item.id, serverID: serverID),
                    OfflineImageHelper.thumbnailURL(for: item.id, serverID: serverID)
                ].compactMap { $0 }
            }
        }
        return urls + EpisodeUpNextScreen.serverImageURLs(for: item, role: role, serverID: serverID)
    }

    // MARK: - Overlay

    private var overlay: some View {
        MobilePlayerOverlay(
            viewModel: viewModel,
            viewModes: viewModes,
            pictureInPicture: pictureInPicture,
            item: displayedItem,
            serverID: serverID,
            isOffline: localFileURL != nil,
            showsEpisodeNavigation: usesEpisodeTransportControls,
            layout: .current,
            isVisible: $showCustomOverlay,
            playbackSpeed: $playbackSpeed,
            onInteract: scheduleAutoHide,
            onScrubbing: { scrubbing in
                isScrubbing = scrubbing
                scheduleAutoHide()
            },
            onClose: { closePlayer() },
            fullScreen: MacPlatform.isMac
                ? PlayerFullScreenControl(isFullScreen: isFullScreen, toggle: toggleWindowFullScreen)
                : nil
        )
    }

    // MARK: - Helpers

    private func closePlayer(reason: PlayerDiagnostics.TeardownReason = .userStop) {
        viewModel.player?.pause()
        // Capture BEFORE stop(): stop() nils the player, and for
        // offline playback it hits no await first, so it completes long
        // before the dismiss animation lets onDisappear run -- which is
        // where the offline save lives. The position was silently lost
        // every time the X was used.
        saveOfflinePositionIfNeeded()
        // Close first (#591). The player is released and the stopped report
        // persisted before beginStop returns; delivery carries on behind the
        // dismissal, and onDisappear waits on the same task for the work that
        // has to follow it (delete-after-watching, .playbackDidStop).
        viewModel.beginStop(reason: reason)
        dismiss()
    }

    /// Persists the offline resume point. Safe to call more than once: the
    /// last call before the player is torn down wins, and it no-ops once the
    /// player is gone.
    @discardableResult
    private func saveOfflinePositionIfNeeded() -> StoppedDownload? {
        // A natural end already saved the item as finished; the stopped
        // player's clock must not overwrite that.
        // livePositionTicks, not the player's clock: until the resume seek
        // lands the clock reads zero, and closing in that window used to save
        // zero over the stored position (#593).
        // Nor is zero one to save: nothing of it was played.
        guard localFileURL != nil, !viewModel.playbackEnded, viewModel.player != nil,
              let ticks = viewModel.livePositionTicks(), ticks > 0 else { return nil }
        DownloadManager.shared.savePlaybackPosition(
            itemId: displayedItem.id, serverID: serverID, userID: viewModel.userID, playID: viewModel.playID,
            positionTicks: ticks, finished: false)
        let stopped = StoppedDownload(itemID: displayedItem.id, playID: viewModel.playID, positionTicks: ticks)
        stoppedDownload = stopped
        return stopped
    }
}

// MARK: - Leaving the player

/// A downloaded item and where its playback stopped.
struct StoppedDownload: Equatable {
    let itemID: String
    let playID: String
    let positionTicks: Int64
}

extension MobilePlayerView {
    /// Stops playback, then acts on the downloads it played (Delete downloads
    /// after watching) once the stopped report is on its way.
    private func playerDidDisappear() {
        UIApplication.shared.isIdleTimerDisabled = false
        viewModel.player?.pause()
        // The close button saved before the player went; read its record
        // too, since @State written there may not read back yet.
        let savedNow = saveOfflinePositionIfNeeded()
        let stopTask = viewModel.beginStop(reason: .viewDisappeared)
        let finishedDownloads = finishedDownloadItemIDs
        let stopped = (savedNow ?? stoppedDownload).flatMap { finishedDownloads.contains($0.itemID) ? nil : $0 }
        Task {
            await stopTask.value
            for itemId in finishedDownloads {
                await DownloadManager.shared.handleOfflinePlaybackFinished(
                    itemId: itemId,
                    serverID: serverID,
                    userID: viewModel.userID
                )
            }
            if let stopped {
                await DownloadManager.shared.handleOfflinePlaybackFinished(
                    itemId: stopped.itemID,
                    serverID: serverID,
                    userID: viewModel.userID,
                    stopped: stopped
                )
            }
            NotificationCenter.default.post(name: .playbackDidStop, object: nil)
        }
    }
}

// MARK: - Menu bar and keyboard commands

extension MobilePlayerView {
    /// A menu-bar or keyboard command (Space, arrows, F, M, C, Esc, …).
    private func handleCommand(_ command: AppCommand) {
        switch command {
        case .playPause:
            viewModel.togglePlayPause()
        case .skip(let seconds):
            viewModel.skip(by: seconds)
        case .nextEpisode:
            Task { await viewModel.playNextEpisode() }
        case .previousEpisode:
            Task { await viewModel.playPreviousEpisode() }
        case .toggleMute:
            viewModel.toggleMute()
        case .setQuality(let quality):
            Task { await viewModel.changeQuality(quality) }
        case .toggleFullScreen:
            toggleWindowFullScreen()
        case .escape:
            switch PlayerEscapeAction.forWindow(isFullScreen: isWindowFullScreen) {
            case .exitFullScreen: toggleWindowFullScreen()
            case .closePlayer: closePlayer()
            }
            return
        case .toggleSubtitles:
            // Switched by PlayerCommandBinding, which remembers the last track.
            break
        case .railSection, .search, .settings:
            return
        }
        // Show what the key did (the scrubber moving, the pill changing).
        revealControls()
    }

    private var isWindowFullScreen: Bool {
#if targetEnvironment(macCatalyst)
        MacWindow.isFullScreen
#else
        false
#endif
    }

    private func toggleWindowFullScreen() {
#if targetEnvironment(macCatalyst)
        MacWindow.toggleFullScreen()
        // The window reports the new state only once AppKit's transition
        // has finished, after the resize that refreshes it.
        Task {
            try? await Task.sleep(for: .seconds(1))
            refreshFullScreenState()
        }
#endif
    }

    /// Re-reads the window's full-screen state, which can also change from
    /// the green window button, ⌃⌘F or a swipe out of the Space.
    private func refreshFullScreenState() {
        if isFullScreen != isWindowFullScreen { isFullScreen = isWindowFullScreen }
    }

    /// Whether any of the player's own UI is up, so the Mac pointer stays.
    private var isPlayerChromeVisible: Bool {
        showCustomOverlay || viewModel.player == nil || viewModel.episodeUpNext != nil || viewModel.upNext != nil
    }

    private func revealControls() {
        if !showCustomOverlay { showCustomOverlay = true }
        scheduleAutoHide()
    }
}

// MARK: - Controls auto-hide (#807)

extension MobilePlayerView {
    private var autoHide: PlayerControlsAutoHide {
        PlayerControlsAutoHide(
            controlsVisible: showCustomOverlay,
            isScrubbing: isScrubbing,
            menuOpen: menuOpen || presentationProbe.isShowingPresentation,
            voiceOver: UIAccessibility.isVoiceOverRunning
        )
    }

    private func scheduleAutoHide() {
        hideTask?.cancel()
        guard autoHide.runsIdleTimer else { return }
        hideTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                switch autoHide.timeout {
                case .hide:
                    showCustomOverlay = false
                    return
                case .stop:
                    return
                case .waitForMenuToClose:
                    // The Mac says when its menus close (menuOpen); iPhone
                    // and iPad menus do not, so look again until it is gone,
                    // then count down afresh.
                    while !Task.isCancelled, autoHide.timeout == .waitForMenuToClose {
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                }
            }
        }
    }
}

/// Registers the player with the menu bar while it is on screen and
/// remembers the last subtitle track for Toggle Subtitles. The Mac's
/// mouse-move reveal lives in `PlayerPointerHiding`.
private struct PlayerCommandBinding: ViewModifier {
    @ObservedObject var viewModel: PlayerViewModel
    let perform: (AppCommand) -> Void
    @State private var targetID = UUID()
    @State private var lastSubtitleTrackID: String?

    func body(content: Content) -> some View {
        content
            .onAppear {
                AppCommandCenter.shared.registerPlayer(.init(id: targetID, viewModel: viewModel) { command in
                    if command == .toggleSubtitles {
                        viewModel.toggleSubtitles(lastSelectedID: lastSubtitleTrackID)
                    }
                    perform(command)
                })
            }
            .onDisappear {
                AppCommandCenter.shared.unregisterPlayer(id: targetID)
            }
            .onChange(of: viewModel.selectedSubtitleTrackId) { _, id in
                if let id, id != "off" { lastSubtitleTrackID = id }
            }
    }
}

// MARK: - Leaving the app

extension MobilePlayerView {
    private func sceneDidChange(to newPhase: ScenePhase) {
        // The Up Next countdown only runs while the app is in front.
        if newPhase == .active {
            viewModel.resumeUpNextCountdown()
            viewModel.appIsBack()
        } else {
            viewModel.pauseUpNextCountdown()
        }
        // Picture in Picture and AirPlay are the ways to keep watching
        // outside the app on iPhone and iPad; leaving it otherwise stops
        // playback, and so does the end of AirPlay after that.
        // The Mac keeps the player (see PlayerBackgroundPolicy).
        guard PlayerBackgroundPolicy.stopsPlayback(
            phase: newPhase,
            isPictureInPictureActive: pictureInPicture.isActive,
            isOnReceiver: viewModel.videoIsOnReceiver,
            isMac: MacPlatform.isMac
        ) else {
            // With Picture in Picture on as well, the end of AirPlay leaves
            // that to go on.
            if newPhase == .background, viewModel.videoIsOnReceiver, !pictureInPicture.isActive, !MacPlatform.isMac {
                viewModel.playOnWithoutTheApp { stopForLeavingTheApp() }
            }
            return
        }
        stopForLeavingTheApp()
    }

    /// Picture in Picture closed with its X while the app is in the
    /// background: nothing will bring this player back, so it stops as
    /// leaving the app without PiP does (a stopped report, the resume
    /// position saved) instead of sitting paused with the session open.
    private func pictureInPictureDidEnd() {
        guard PlayerBackgroundPolicy.stopsWhenPictureInPictureEnds(
            restored: pictureInPicture.endedByRestore,
            appIsInBackground: pictureInPicture.appIsInBackground(),
            isMac: MacPlatform.isMac
        ) else { return }
        if viewModel.videoIsOnReceiver {
            viewModel.playOnWithoutTheApp { stopForLeavingTheApp() }
        } else {
            stopForLeavingTheApp()
        }
    }

    private func stopForLeavingTheApp() {
        viewModel.player?.pause()
        saveOfflinePositionIfNeeded()
        viewModel.beginStop(reason: .sceneBackground)
        dismiss()
    }
}

/// What leaving the app does to the player.
///
/// On the Mac, switching to another app moves the scene to `.background`
/// (seen on macOS 27: activating Finder is enough, the window need not be
/// hidden). Treating that like an iPhone going home stopped and closed the
/// player every time the viewer clicked another window, so their subtitle
/// and audio picks were gone when they came back. A Mac player, like
/// QuickTime's, carries on behind other windows.
enum PlayerBackgroundPolicy {
    static func stopsPlayback(
        phase: ScenePhase, isPictureInPictureActive: Bool, isOnReceiver: Bool = false, isMac: Bool
    ) -> Bool {
        phase == .background && !isPictureInPictureActive && !isOnReceiver && !isMac
    }

    /// PiP just stopped. Only its X, with the app in the background, leaves
    /// a player nothing will bring back. A restore can report the stop while
    /// the app is still in the background, so it is told apart by AVKit's
    /// restore callback, not by the app state.
    static func stopsWhenPictureInPictureEnds(restored: Bool, appIsInBackground: Bool, isMac: Bool) -> Bool {
        !restored && appIsInBackground && !isMac
    }
}
