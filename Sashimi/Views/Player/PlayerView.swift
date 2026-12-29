import SwiftUI
import AVKit

struct PlayerView: View {
    let item: BaseItemDto
    var serverID: String?
    var startFromBeginning: Bool = false
    var channelContext: ChannelPlaybackContext?

    @StateObject private var viewModel: PlayerViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    init(
        item: BaseItemDto,
        serverID: String? = nil,
        startFromBeginning: Bool = false,
        channelContext: ChannelPlaybackContext? = nil
    ) {
        self.item = item
        self.serverID = serverID
        self.startFromBeginning = startFromBeginning
        self.channelContext = channelContext
        _viewModel = StateObject(wrappedValue: PlayerViewModel(
            serverID: serverID,
            channelContext: channelContext
        ))
    }

    /// Distinguishes THIS presentation of the player in the log.
    ///
    /// SwiftUI recreating this view (a `fullScreenCover` whose binding changes,
    /// a parent whose identity moves) produces a second `@StateObject` and a
    /// second `.task`, and therefore a second server play session — which from
    /// the server's side is indistinguishable from one session restarting.
    /// A view tag plus the view model's own tag separates the two cases.
    @State private var viewTag = String(UUID().uuidString.prefix(8))
    /// Bumped by "Try Again". The load is the view's `.task`, keyed on this,
    /// so a retry is cancelled with the view exactly like the first load.
    @State private var loadAttempt = 0

    /// The new player's first frame is on screen (AVKit's `isReadyForDisplay`).
    @State private var pictureReady = false
    /// The item is ready but no frame has come: stop waiting for one (an
    /// audio-only stream never produces one) rather than cover it for good.
    @State private var coverGaveUp = false

    private var phase: PlayerScreenPhase {
        PlayerScreenPhase.resolve(for: viewModel)
    }

    private var coversPlayer: Bool {
        PlayerScreenPhase.coversPlayer(phase: phase, isReadyForDisplay: pictureReady, gaveUp: coverGaveUp)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            switch phase {
            case .loading:
                EmptyView()
            case .error:
                errorView
            case .upNext:
                if let upNext = viewModel.episodeUpNext {
                    // In place of the player rather than over it: AVKit's view
                    // would otherwise keep the remote's focus and Menu press.
                    upNextScreen(upNext)
                        .transition(.opacity)
                }
            case .playing:
                switch PlayerSurfaceKind.resolve(engine: viewModel.engine, hasAVPlayer: viewModel.player != nil) {
                case .mpv:
                    mpvSurface
                case .apple:
                    if let player = viewModel.player {
                        playerSurface(player)
                    }
                case nil:
                    EmptyView()
                }
            }

            // One loading layer for both the load itself and the wait for the
            // new player's first frame, so the spinner never hands over to a
            // black AVKit screen on the way to the picture.
            if phase == .loading || coversPlayer {
                loadingView
                    .transition(.opacity)
                    .zIndex(5)
            }

            // A channel's break between slots. Up here rather than in the
            // player's overlay: tuning in during a break creates no player
            // until the programme starts, and the overlay lives inside it —
            // so the card never showed and the viewer sat on a black screen.
            if let card = viewModel.upNext {
                UpNextCardView(card: card)
                    .ignoresSafeArea()
                    // The player waits underneath.
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isModal)
                    .zIndex(10)
            }

            // "Lowering quality for your connection", "Quality: 480p · 4 Mbps":
            // over the picture, so it shows without bringing up the controls.
            if phase == .playing, !coversPlayer, let notice = viewModel.playbackNotice {
                PlaybackNoticeBanner(text: notice)
                    .zIndex(11)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: coversPlayer)
        .onChange(of: viewModel.player) { _, _ in
            // A new player is a new AVPlayerViewController: wait for its frame.
            pictureReady = false
            coverGaveUp = false
        }
        .onChange(of: viewModel.engine.map { ObjectIdentifier($0) }) { _, _ in
            // A new engine (first load, or mpv's one retry) has no frame yet.
            pictureReady = false
            coverGaveUp = false
        }
        .task(id: viewModel.isPlayerReady) {
            guard viewModel.isPlayerReady else { return }
            try? await Task.sleep(nanoseconds: 2 * NSEC_PER_SEC)
            guard !Task.isCancelled else { return }
            coverGaveUp = true
        }
        .motion(.easeInOut(duration: 0.5), value: viewModel.upNext)
        .animation(.easeInOut(duration: 0.4), value: viewModel.episodeUpNext == nil)
        .animation(.easeInOut(duration: 0.3), value: viewModel.playbackNotice)
        .task(id: loadAttempt) {
            // One `view.task` line per presentation (and per retry). Two lines with different
            // `view` tags for the same item means SwiftUI rebuilt the player;
            // two `load.begin` lines under the same `vm` tag means one view
            // model was asked to load twice. Those need different fixes, and
            // the server cannot tell them apart.
            PlayerDiagnostics.event(.viewTask, [
                PlayerDiagnostics.field("view", viewTag),
                PlayerDiagnostics.field("item", item.id),
                PlayerDiagnostics.field("type", item.type?.rawValue),
                PlayerDiagnostics.field("startFromBeginning", startFromBeginning),
                PlayerDiagnostics.field("loadAttempt", loadAttempt)
            ])
            await viewModel.loadMedia(item: item, startFromBeginning: startFromBeginning)
            await viewModel.announceStation()
        }
        // Live channels keep the screen on (see keepsScreenAwake); the system
        // default is restored the moment the player goes away.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = viewModel.keepsScreenAwake }
        .onChange(of: viewModel.keepsScreenAwake) { _, awake in
            UIApplication.shared.isIdleTimerDisabled = awake
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            PlayerDiagnostics.event(.viewDisappear, [
                PlayerDiagnostics.field("view", viewTag),
                PlayerDiagnostics.field("item", item.id)
            ])
            viewModel.pausePlayback()
            viewModel.beginStop(reason: .viewDisappeared)
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .background else { return }
            viewModel.pausePlayback()
            viewModel.beginStop(reason: .sceneBackground)
            dismiss()
        }
        // The server dashboard's Stop: leave exactly as Back does, so the
        // position is reported and the transcode ended (#723).
        .onReceive(NotificationCenter.default.publisher(for: .remotePlaybackStopRequested)) { _ in
            PlayerDiagnostics.event(.viewDismiss, [
                PlayerDiagnostics.field("view", viewTag),
                PlayerDiagnostics.field("trigger", "remote-stop")
            ])
            viewModel.pausePlayback()
            viewModel.beginStop(reason: .remoteStop)
            dismiss()
        }
        .onChange(of: viewModel.playbackEnded) { _, ended in
            // The view model shows the Up Next card whenever there is
            // anything to offer; with nothing to offer the player closes.
            if ended && viewModel.episodeUpNext == nil {
                PlayerDiagnostics.event(.viewDismiss, [
                    PlayerDiagnostics.field("view", viewTag),
                    PlayerDiagnostics.field("trigger", "playback-ended")
                ])
                dismiss()
            }
        }
        .onChange(of: viewModel.errorMessage) { _, message in
            guard let message else { return }
            PlayerDiagnostics.failure(.viewError, [
                PlayerDiagnostics.field("view", viewTag),
                PlayerDiagnostics.field("item", item.id),
                PlayerDiagnostics.field("message", message)
            ])
        }
    }

    private var loadingView: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 28) {
                LoadingWheel().scaleEffect(1.5).accessibilityHidden(viewModel.playbackNotice != nil)
                if let notice = viewModel.playbackNotice {
                    Text(notice)
                        .font(.headline)
                        .foregroundStyle(.white)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func playerSurface(_ player: AVPlayer) -> some View {
        TVPlayerView(
            player: player,
            viewModel: viewModel,
            item: item,
            onDismiss: { dismissFromPlayer(trigger: "menu-button") },
            onReadyForDisplay: { ready in pictureReady = ready }
        )
        .ignoresSafeArea()
        .onAppear { viewModel.loadAllTracks() }
        .onChange(of: viewModel.tracksVersion) { _, _ in viewModel.loadAllTracks() }
    }

    /// The mpv screen with Sashimi's controls. Menu at the top level
    /// leaves through the same path as the Apple screen's Menu.
    private var mpvSurface: some View {
        MPVPlayerSurface(
            viewModel: viewModel,
            onDismiss: { dismissFromPlayer(trigger: "menu-button") },
            onReadyForDisplay: { ready in pictureReady = ready }
        )
        .ignoresSafeArea()
    }

    private func dismissFromPlayer(trigger: String) {
        PlayerDiagnostics.event(.viewDismiss, [
            PlayerDiagnostics.field("view", viewTag),
            PlayerDiagnostics.field("trigger", trigger)
        ])
        // Close first; the stopped report and transcode
        // cleanup carry on behind the dismissal (#591).
        viewModel.beginStop(reason: .userStop)
        dismiss()
    }

    private func upNextScreen(_ upNext: EpisodeUpNext) -> some View {
        EpisodeUpNextScreen(
            upNext: upNext,
            imageURLs: { item, role in
                EpisodeUpNextScreen.serverImageURLs(for: item, role: role, serverID: serverID)
            },
            serverID: serverID,
            onPlay: { Task { await viewModel.playUpNextEpisode() } },
            onSkip: { viewModel.skipUpNextEpisode() },
            onCancel: { viewModel.cancelUpNext() },
            onReplay: { Task { await viewModel.replayCurrentItem() } },
            onDone: {
                PlayerDiagnostics.event(.viewDismiss, [
                    PlayerDiagnostics.field("view", viewTag),
                    PlayerDiagnostics.field("trigger", "up-next-done")
                ])
                viewModel.beginStop(reason: .userStop)
                dismiss()
            }
        )
    }

    private var errorView: some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 60)).foregroundStyle(.red)
            Text("Playback Error").font(.title2)
            Text(viewModel.errorMessage ?? String(localized: "Unknown error"))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 40) {
                // A load that timed out or failed is often worth one more go
                // (a server waking up, a link that came back) without making
                // the viewer find the title again. Not past Plex's paywall.
                if PlayerScreenPhase.offersRetry(for: viewModel.error) {
                    Button("Try Again") { loadAttempt += 1 }
                }
                Button("Dismiss") {
                    PlayerDiagnostics.event(.viewDismiss, [
                        PlayerDiagnostics.field("view", viewTag),
                        PlayerDiagnostics.field("trigger", "error-dismiss")
                    ])
                    viewModel.beginStop(reason: .userStop)
                    dismiss()
                }
            }
        }
        // Focus lands on a button, which doesn't say what went wrong.
        .announces(viewModel.errorMessage)
    }
}
