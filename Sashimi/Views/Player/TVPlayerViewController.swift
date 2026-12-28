import SwiftUI
import AVKit

// MARK: - SwiftUI Bridge

struct TVPlayerView: UIViewControllerRepresentable {
    let player: AVPlayer
    @ObservedObject var viewModel: PlayerViewModel
    let item: BaseItemDto
    let onDismiss: () -> Void
    /// Reports AVKit's `isReadyForDisplay`: whether the first frame is up.
    var onReadyForDisplay: (Bool) -> Void = { _ in }
    @ObservedObject var playbackSettings = PlaybackSettings.shared
    /// Observed so a view-mode pick re-runs `updateUIViewController`, which
    /// applies it to the live picture without restarting playback.
    @ObservedObject var viewModes = VideoViewModeStore.shared

    private var usesEpisodeTransportControls: Bool {
        viewModel.transitionState.usesEpisodeTransportControls(
            isEnabled: playbackSettings.showEpisodeNavigationControls
        )
    }

    /// A channel has no scrubber, skip or chapter to offer — only the station
    /// bar — and AVKit's transport bar, while up, takes the clickpad's up and
    /// down away from channel changes. So a channel turns it off and the
    /// container handles every press itself.
    private var showsAVKitControls: Bool {
        !usesEpisodeTransportControls && !viewModel.isWatchingStation
    }

    func makeUIViewController(context: Context) -> PlayerContainerVC {
        let container = PlayerContainerVC()
        container.view.backgroundColor = .black

        let playerVC = AVPlayerViewController()
        playerVC.player = player
        playerVC.showsPlaybackControls = showsAVKitControls
        playerVC.delegate = context.coordinator
        playerVC.videoGravity = viewModes.activeMode.videoGravity

        // Subtitles are rendered by our own overlay and selected through the
        // custom captions.bubble menu below, but AVPlayerViewController also
        // shows its native subtitle panel whenever the player item exposes
        // legible options — a second, non-functional subtitle control. The
        // no-match language sentinel empties the native subtitle tab while
        // keeping the native AUDIO tab (the only audio control on tvOS).
        playerVC.allowedSubtitleOptionLanguages = [""]

        playerVC.transportBarCustomMenuItems = buildMenus(includeAudio: transportBarIncludesAudio)

        // Embed AVPVC as child VC (not modal — avoids dismiss lifecycle issues)
        container.addChild(playerVC)
        playerVC.view.frame = container.view.bounds
        playerVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.view.addSubview(playerVC.view)
        playerVC.didMove(toParent: container)

        context.coordinator.playerVC = playerVC
        context.coordinator.onReadyForDisplay = onReadyForDisplay
        context.coordinator.readyForDisplayObservation = playerVC.observe(
            \.isReadyForDisplay,
            options: [.initial, .new]
        ) { [weak coordinator = context.coordinator] controller, _ in
            let ready = controller.isReadyForDisplay
            // Never during a SwiftUI update: the callback sets view state.
            DispatchQueue.main.async { coordinator?.onReadyForDisplay(ready) }
        }
        context.coordinator.currentViewModel = viewModel
        context.coordinator.currentItem = viewModel.currentItem ?? item

        // Add content overlay (subtitles, info, clock)
        setupOverlay(on: playerVC, container: container, context: context)

        container.wireStationControls(coordinator: context.coordinator, model: viewModel, onExit: onDismiss)

        return container
    }

    func updateUIViewController(_ container: PlayerContainerVC, context: Context) {
        guard let playerVC = context.coordinator.playerVC else { return }

        // Update player if changed (quality switch recreates player)
        if playerVC.player !== player {
            playerVC.player = player
        }

        // The gravity lives on the controller, not the player, so it survives
        // the player swap above and every stream rebuild.
        let gravity = viewModes.activeMode.videoGravity
        if playerVC.videoGravity != gravity {
            playerVC.videoGravity = gravity
        }

        // Rebuild menus when selection state changes
        playerVC.transportBarCustomMenuItems = buildMenus(includeAudio: transportBarIncludesAudio)

        context.coordinator.onReadyForDisplay = onReadyForDisplay

        // Update stored state and overlay
        let displayItem = viewModel.currentItem ?? item
        context.coordinator.currentViewModel = viewModel
        context.coordinator.currentItem = displayItem
        context.coordinator.updateOverlay()

        if let navigationVC = context.coordinator.navigationVC {
            let shouldShow = usesEpisodeTransportControls
            playerVC.showsPlaybackControls = showsAVKitControls
            let wasHidden = navigationVC.view.isHidden
            navigationVC.update(
                state: viewModel.transitionState,
                showEpisodeNavigationControls: usesEpisodeTransportControls,
                player: player
            )
            navigationVC.settingsMenu = UIMenu(children: buildMenus(includeAudio: true))
            navigationVC.view.isHidden = !shouldShow
            if wasHidden != navigationVC.view.isHidden {
                container.setNeedsFocusUpdate()
                container.updateFocusIfNeeded()
            }
        }

        // Update skip button visibility. Whenever the visibility changes we
        // also kick the focus engine via setNeedsFocusUpdate so the container's
        // preferredFocusEnvironments override is re-evaluated — without this
        // the button can appear on screen but stay unfocused, which on tvOS
        // looks like the button is missing entirely (no remote response).
        if let skipVC = context.coordinator.skipVC {
            let wasHidden = skipVC.view.isHidden
            if viewModel.showingSkipButton, let segment = viewModel.currentSegment {
                skipVC.update(segment: segment) { [weak viewModel] in
                    viewModel?.player?.currentTime().seconds ?? .nan
                }
                if wasHidden {
                    skipVC.view.isHidden = false
                    container.updateSkipPillFocus { $0.pillShows = true }
                }
            } else if !wasHidden {
                skipVC.view.isHidden = true
                skipVC.update(segment: nil)
                container.updateSkipPillFocus { $0.pillShows = false }
            }
        }
    }

    /// Our Audio menu joins the transport bar only when the native Audio tab
    /// can't switch tracks (a transcode carries one). Re-evaluated on every
    /// update, so it appears once `audioTracks` loads.
    private var transportBarIncludesAudio: Bool {
        TransportAudioMenuPolicy.includesAudioMenu(
            usesServerSideAudioSelection: viewModel.usesServerSideAudioSelection,
            audioTrackCount: viewModel.audioTracks.count
        )
    }

    /// The screen is going away (Back, or the view model swapping the player
    /// out during a rebuild). Let go of the player here rather than relying on
    /// the controller being deallocated: nothing that outlives the screen may
    /// keep the AVPlayer, and with it the stream and its audio, alive.
    static func dismantleUIViewController(_ container: PlayerContainerVC, coordinator: Coordinator) {
        coordinator.readyForDisplayObservation?.invalidate()
        coordinator.readyForDisplayObservation = nil
        coordinator.playerVC?.player = nil
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onDismiss: onDismiss)
    }

    // MARK: - Overlay Setup

    private func setupOverlay(on playerVC: AVPlayerViewController, container: PlayerContainerVC, context: Context) {
        let displayItem = viewModel.currentItem ?? item
        let overlay = PlayerContentOverlay(viewModel: viewModel, item: displayItem, controlsVisible: false)
        let hosting = UIHostingController(rootView: overlay)
        hosting.view.backgroundColor = .clear
        hosting.view.isUserInteractionEnabled = false

        playerVC.addChild(hosting)
        if let contentOverlay = playerVC.contentOverlayView {
            hosting.view.frame = contentOverlay.bounds
            hosting.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            contentOverlay.addSubview(hosting.view)
        }
        hosting.didMove(toParent: playerVC)
        context.coordinator.hostingController = hosting

        // Skip button: install as a sibling of playerVC.view inside the container,
        // NOT inside the AVPlayerViewController. This is the only way to get a
        // skip button that is BOTH always visible AND focusable on tvOS:
        //
        //   - contentOverlayView is visible but isUserInteractionEnabled is false
        //     (verified: previous fix d337c87 — button never received focus).
        //   - customOverlayViewController is focusable but only displays alongside
        //     the transport bar (verified: previous fix c564952 — button hidden
        //     during normal playback).
        //
        // Putting it in the container with a custom focus environment gives us
        // both: the view is part of the normal hierarchy so it always renders,
        // and the container's preferredFocusEnvironments override forces the
        // focus engine onto the button while a segment is active.
        let skipVC = SkipButtonViewController()
        // Weak: the coordinator holds this button (and the
        // AVPlayerViewController). A strong capture here made a cycle that
        // leaked every player screen together with its AVPlayer, which kept
        // loading — and, once something resumed it, playing — after the
        // viewer had left.
        skipVC.onSkip = { [weak coordinator = context.coordinator] in
            coordinator?.skipSegmentTapped()
        }
        skipVC.view.translatesAutoresizingMaskIntoConstraints = false
        skipVC.view.isHidden = true

        container.addChild(skipVC)
        container.view.addSubview(skipVC.view)
        skipVC.didMove(toParent: container)

        // Pin the skip button overlay to the full container so its internal
        // button constraints (bottom-right with insets) can position relative
        // to the screen rather than a zero-size frame.
        NSLayoutConstraint.activate([
            skipVC.view.leadingAnchor.constraint(equalTo: container.view.leadingAnchor),
            skipVC.view.trailingAnchor.constraint(equalTo: container.view.trailingAnchor),
            skipVC.view.topAnchor.constraint(equalTo: container.view.topAnchor),
            skipVC.view.bottomAnchor.constraint(equalTo: container.view.bottomAnchor),
        ])

        container.skipVC = skipVC
        container.playerVC = playerVC
        container.wireSkipPill(model: viewModel)
        context.coordinator.container = container
        context.coordinator.skipVC = skipVC

        let navigationVC = EpisodeNavigationViewController()
        // Weak, and the view model only: a closure naming `viewModel` bare
        // captures this whole struct, AVPlayer included, for as long as the
        // navigation controller lives (see dismantleUIViewController).
        navigationVC.onPrevious = { [weak viewModel = self.viewModel] in
            Task { @MainActor in await viewModel?.playPreviousEpisode() }
        }
        navigationVC.onNext = { [weak viewModel = self.viewModel] in
            Task { @MainActor in await viewModel?.playNextEpisode() }
        }
        navigationVC.settingsMenu = UIMenu(children: buildMenus(includeAudio: true))
        navigationVC.view.translatesAutoresizingMaskIntoConstraints = false
        navigationVC.view.isHidden = !usesEpisodeTransportControls
        container.addChild(navigationVC)
        container.view.addSubview(navigationVC.view)
        navigationVC.didMove(toParent: container)
        NSLayoutConstraint.activate([
            navigationVC.view.leadingAnchor.constraint(equalTo: container.view.leadingAnchor),
            navigationVC.view.trailingAnchor.constraint(equalTo: container.view.trailingAnchor),
            navigationVC.view.topAnchor.constraint(equalTo: container.view.topAnchor),
            navigationVC.view.bottomAnchor.constraint(equalTo: container.view.bottomAnchor)
        ])
        container.navigationVC = navigationVC
        context.coordinator.navigationVC = navigationVC
        navigationVC.update(state: viewModel.transitionState, showEpisodeNavigationControls: usesEpisodeTransportControls, player: player)
    }

    // MARK: - Coordinator

    class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        let onDismiss: () -> Void
        var playerVC: AVPlayerViewController?
        var hostingController: UIHostingController<PlayerContentOverlay>?
        var skipVC: SkipButtonViewController?
        weak var container: PlayerContainerVC?
        var navigationVC: EpisodeNavigationViewController?
        var onReadyForDisplay: (Bool) -> Void = { _ in }
        var readyForDisplayObservation: NSKeyValueObservation?
        var controlsVisible = false
        weak var currentViewModel: PlayerViewModel?
        var currentItem: BaseItemDto?

        init(onDismiss: @escaping () -> Void) {
            self.onDismiss = onDismiss
        }

        func skipSegmentTapped() {
            Task { @MainActor in
                self.currentViewModel?.skipCurrentSegment()
            }
        }

        // Called when user presses Menu with transport bar hidden
        func playerViewControllerShouldDismiss(_ playerViewController: AVPlayerViewController) -> Bool {
            onDismiss()
            return false
        }

        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            willTransitionToVisibilityOfTransportBar visible: Bool,
            with coordinator: AVPlayerViewControllerAnimationCoordinator
        ) {
            coordinator.addCoordinatedAnimations({
                self.controlsVisible = visible
                self.updateOverlay()
                self.placeSkipPill()
                self.container?.transportBarWillChange(visible: visible)
            }, completion: nil)
        }

        /// How far AVKit's transport bar reaches up from the screen's bottom,
        /// to the top of its round buttons. AVKit has no API for it; measured
        /// on an Apple TV 4K, 2026-12.
        static let transportBarHeight: CGFloat = 282

        /// Above the transport bar while it shows, so the pill never covers
        /// the progress line or the time left (#945).
        func placeSkipPill() {
            guard let skipVC, skipVC.isViewLoaded else { return }
            skipVC.rise(above: controlsVisible ? skipVC.view.bounds.maxY - Self.transportBarHeight : nil)
        }

        func updateOverlay() {
            guard let viewModel = currentViewModel, let item = currentItem else { return }
            hostingController?.rootView = PlayerContentOverlay(
                viewModel: viewModel,
                item: item,
                controlsVisible: controlsVisible
            )
        }
    }
}

// MARK: - Container VC (supports focus redirection to skip button)

class PlayerContainerVC: UIViewController {
    var skipVC: SkipButtonViewController?
    var navigationVC: EpisodeNavigationViewController?
    weak var playerVC: AVPlayerViewController?
    /// Whether the Skip pill or AVKit's controls have the remote (#971).
    var skipPillFocus = SkipPillFocus()
    /// When the remote was last pressed or touched, to tell a transport bar
    /// the viewer asked for from the one AVKit shows by itself.
    let remoteInputWatcher = RemoteInputWatcher(target: nil, action: nil)
    // swiftlint:disable discouraged_optional_boolean
    /// The player's pause state for Play/Pause on the pill: nil before it
    /// has one, as `PlayerViewModel.playbackIsPaused()`.
    var skipPillIsPaused: () -> Bool? = { nil }
    // swiftlint:enable discouraged_optional_boolean
    var skipPillSetPaused: (Bool) -> Void = { _ in }
    /// Menu on the pill while the transport bar is up, ahead of the
    /// presentation's own dismissal.
    private(set) lazy var skipMenuRouter = MPVMenuPressRouter { [weak self] in
        self?.updateSkipPillFocus { $0.handBackToControls() }
    }

    /// Channel up/down while watching a station. A click on the top or bottom of
    /// the clickpad flips stations, the way a TV remote's channel buttons do.
    /// Gesture recognisers rather than pressesBegan: the focused AVKit view gets
    /// presses first and the container would never see them.
    var onStationStep: (Int) -> Void = { _ in }
    var canStepStation: () -> Bool = { false }
    var onStationInfo: () -> Void = {}
    var onStationPlayPause: () -> Void = {}
    var onStationOptions: () -> Void = {}
    var onStationExit: () -> Void = {}
    var onStationGuide: () -> Void = {}

    /// While the Skip pill has the remote, route the focus engine to it. Otherwise
    /// give focus back to the AVPlayerViewController so the user retains
    /// normal playback controls.
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let skipVC, !skipVC.view.isHidden, skipPillFocus.pillOwnsFocus {
            return [skipVC.view]
        }
        if let navigationVC,
           !navigationVC.view.isHidden,
           !navigationVC.preferredFocusEnvironments.isEmpty {
            return [navigationVC]
        }
        if let playerVC {
            return [playerVC]
        }
        return super.preferredFocusEnvironments
    }
}

/// UIView subclass that lets touches pass through to underlying views except
/// where one of its visible subviews (e.g. the skip button) is hit. This
/// keeps the AVPlayerViewController fully usable when the skip button is
/// hidden — without this, the full-bounds wrapper would swallow remote input.
class PassthroughView: UIView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        for subview in subviews where !subview.isHidden && subview.alpha > 0 {
            let converted = convert(point, to: subview)
            if subview.point(inside: converted, with: event) {
                return true
            }
        }
        return false
    }
}

// MARK: - Content Overlay (info bar, subtitles, clock)

struct PlayerContentOverlay: View {
    @ObservedObject var viewModel: PlayerViewModel
    let item: BaseItemDto
    var controlsVisible: Bool = false

    @State private var clockTime = Date()
    private let clockTimer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            // Subtitles (always active)
            SubtitleOverlay(manager: viewModel.subtitleManager)

            // The channel's banner, or its mark while the banner is down.
            StationOverlay(viewModel: viewModel, controlsVisible: controlsVisible)

            // Top info bar + clock (only when transport bar is visible)
            if controlsVisible {
                VStack {
                    topInfoBar
                    Spacer()
                }
                // The overlay lives in AVPlayerViewController's contentOverlayView,
                // which applies the tvOS overscan safe area — that ~60px top inset
                // left a black gap above the info scrim and pushed the title too
                // low. Extend the scrim to the top edge; the 44px top padding keeps
                // the content itself overscan-safe (matches the Roku OSD's ~44px).
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: controlsVisible)
        .animation(.easeInOut(duration: 0.35), value: viewModel.stationBanner)
        .onReceive(clockTimer) { _ in
            clockTime = Date()
        }
        // Refresh the delivery chip from the server whenever the overlay opens
        .task(id: controlsVisible) {
            if controlsVisible {
                await viewModel.refreshStreamInfo()
            }
        }
    }

    // MARK: - Top Info Bar

    private var topInfoBar: some View {
        TVPlayerTopInfoBar(
            viewModel: viewModel,
            item: item,
            finishesAt: PlayerInfoText.finishesAt(player: viewModel.player, now: clockTime),
            now: clockTime,
            playing: viewModel.playingBadges
        )
    }
}

/// The Apple TV player's top info bar on its scrim: series logo (or channel
/// avatar), "S2:E7 · Title", the meta line with the delivery chip, and the
/// clock. Both players draw this one, so mpv's screen matches Apple's.
struct TVPlayerTopInfoBar: View {
    @ObservedObject var viewModel: PlayerViewModel
    let item: BaseItemDto
    let finishesAt: String?
    let now: Date
    let playing: PlayingBadges

    var body: some View {
        PlayerInfoBar(
            item: item,
            finishesAt: finishesAt,
            streamInfo: viewModel.streamInfo,
            clock: ClockTime.time(now),
            metrics: .tv,
            playerBadge: PlayerInfoText.playerBadge(engineKind: viewModel.engine?.kind),
            playing: playing
        ) { artwork in
            switch artwork {
            case .channelAvatar(let seriesId):
                AsyncItemImage(
                    itemId: seriesId,
                    imageType: "Primary",
                    maxWidth: 160,
                    contentMode: .fill,
                    fallbackImageTypes: ["Thumb"],
                    tagSource: item
                )
            case .seriesLogo(let seriesId):
                DetailLogo(
                    id: seriesId,
                    url: AsyncItemImage.url(
                        itemId: seriesId, imageType: "Logo",
                        maxWidth: ImageSizing.pixelWidth(points: PlayerInfoBarMetrics.tv.logoMaxWidth),
                        serverID: nil, tagSource: item
                    ),
                    isReported: item.imageTag(for: "Logo", itemId: seriesId) != nil,
                    serverID: nil,
                    maxSize: CGSize(width: PlayerInfoBarMetrics.tv.logoMaxWidth, height: PlayerInfoBarMetrics.tv.logoMaxHeight),
                    title: item.seriesName,
                    font: .system(size: PlayerInfoBarMetrics.tv.seriesNameFont, weight: .semibold),
                    color: .white.opacity(0.9),
                    // The bar is up for seconds, starts over each time, and
                    // names the series nowhere else.
                    patience: .milliseconds(300)
                )
            }
        }
        .padding(.horizontal, 80)
        .padding(.top, 44)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity)
        .background(.black.opacity(0.4))
    }
}
