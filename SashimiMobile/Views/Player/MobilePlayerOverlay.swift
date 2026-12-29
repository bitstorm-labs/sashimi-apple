import AVFoundation
import NukeUI
import SwiftUI

/// iPad or iPhone sizing for the player overlay.
enum MobilePlayerOverlayLayout {
    case pad, phone

    @MainActor
    static var current: MobilePlayerOverlayLayout {
        MobileLayoutIdiom.usesPadLayout ? .pad : .phone
    }

    var infoBar: PlayerInfoBarMetrics { self == .pad ? .pad : .phone }
    var primaryButton: CGFloat { self == .pad ? 84 : 64 }
    var secondaryButton: CGFloat { self == .pad ? 60 : 48 }
    var transportSpacing: CGFloat { self == .pad ? 44 : 28 }
    var edgePadding: CGFloat { self == .pad ? 28 : 16 }
    var scrubPreviewWidth: CGFloat { self == .pad ? 300 : 200 }

    /// The close button is in the top right corner on an iPad, after the
    /// clock, and in the top left on an iPhone and on the Mac, whose window
    /// is closed from the left too. The Mac has the iPad's layout otherwise.
    func closesOnTheRight(isMac: Bool = MacPlatform.isMac) -> Bool { self == .pad && !isMac }
}

/// The iPhone/iPad player's controls, drawn entirely by the app in the Apple
/// TV player's style: the tvOS info bar across the top, large transport in the
/// middle, and a row of pills over a full-width scrubber at the bottom.
/// AVKit draws nothing.
struct MobilePlayerOverlay: View {
    @ObservedObject var viewModel: PlayerViewModel
    @ObservedObject var viewModes: VideoViewModeStore
    @ObservedObject var pictureInPicture: PictureInPictureModel
    /// The item on screen (the view model's, after a transition).
    let item: BaseItemDto
    var serverID: String?
    let isOffline: Bool
    /// Show ⏮/⏭ beside the transport (the episode-navigation setting).
    let showsEpisodeNavigation: Bool
    let layout: MobilePlayerOverlayLayout
    @Binding var isVisible: Bool
    @Binding var playbackSpeed: Float
    /// Any interaction: restarts the auto-hide timer.
    let onInteract: () -> Void
    /// The finger is on the scrubber: the overlay must not hide meanwhile.
    var onScrubbing: (Bool) -> Void = { _ in }
    let onClose: () -> Void
    /// The Mac's full screen: a pill in the bottom row and a double-click on
    /// the picture. Nil on iPhone and iPad, where the player already fills
    /// the screen.
    var fullScreen: PlayerFullScreenControl?
    /// Fixed playback state for previews and snapshot tests; nil reads the player.
    var fixedSnapshot: PlaybackSnapshot?
    var fixedClock: Date?
    /// Where the finger is on the scrubber, for the same.
    var fixedDragTime: Double?

    /// A picture floats over the scrubber: what it would cover steps aside.
    @State private var showsScrubPreview = false

    var body: some View {
        ZStack {
            pictureTapTarget

            if isVisible {
                VStack(spacing: 0) {
                    topBand.modifier(SpokenGroup(order: .title))
                    Spacer(minLength: 0)
                    bottomBand.modifier(SpokenGroup(order: .bottom))
                }
                .transition(.opacity)

                transport
                    .modifier(SpokenGroup(order: .transport))
                    .modifier(StepsAside(isAway: showsScrubPreview))
                    .transition(.opacity)

                // Channel up/down on a touch screen: explicit buttons rather
                // than a swipe, which is easy to trigger by accident.
                if viewModel.isWatchingStation {
                    HStack {
                        Spacer()
                        MobileChannelStepper(
                            // Up is the next station down the guide, as on the Apple TV.
                            onUp: { onInteract(); Task { await viewModel.changeStation(by: 1) } },
                            onDown: { onInteract(); Task { await viewModel.changeStation(by: -1) } }
                        )
                        .modifier(SpokenGroup(order: .channel))
                        .padding(.trailing, layout.edgePadding)
                    }
                    .transition(.opacity)
                }
            }

            // Skip intro/credits stays up whether or not the controls are.
            VStack {
                Spacer()
                skipButton
                    .modifier(SpokenGroup(order: .skip))
                    .padding(.bottom, isVisible ? (layout == .pad ? 150 : 124) : 32)
                    .modifier(StepsAside(isAway: showsScrubPreview))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: isVisible)
    }

    /// Tapping the picture shows or hides the controls. On the Mac a
    /// double-click toggles full screen, as in QuickTime and the TV app.
    @ViewBuilder private var pictureTapTarget: some View {
        if let fullScreen {
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    TapGesture(count: 2)
                        .onEnded { fullScreen.toggle() }
                        .exclusively(before: TapGesture().onEnded { toggleControls() })
                )
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(isVisible ? LocalizedStringKey("Hide Playback Controls") : LocalizedStringKey("Show Playback Controls"))
                .accessibilityAction { toggleControls() }
        } else {
            Button(action: toggleControls) {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isVisible ? LocalizedStringKey("Hide Playback Controls") : LocalizedStringKey("Show Playback Controls"))
        }
    }

    private func toggleControls() {
        isVisible.toggle()
        onInteract()
    }

    // MARK: - Top band (the tvOS info bar)

    private var topBand: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = fixedClock ?? context.date
            let snapshot = fixedSnapshot ?? PlaybackSnapshot.read(viewModel.player)
            HStack(alignment: .center, spacing: layout == .pad ? 18 : 12) {
                if !layout.closesOnTheRight() { closeButton }
                PlayerInfoBar(
                    item: item,
                    finishesAt: snapshot.duration > 0
                        ? PlayerInfoText.finishesAt(remaining: snapshot.remaining, rate: snapshot.rate, now: now)
                        : nil,
                    // Offline there is no server session to describe.
                    streamInfo: isOffline ? nil : viewModel.streamInfo,
                    clock: ClockTime.time(now),
                    metrics: layout.infoBar,
                    playing: viewModel.playingBadges
                ) { artwork in
                    MobileInfoBarArtwork(
                        artwork: artwork,
                        seriesName: item.seriesName,
                        serverID: serverID,
                        metrics: layout.infoBar
                    )
                }
                if layout.closesOnTheRight() { closeButton }
            }
            .padding(.horizontal, layout.edgePadding)
            .padding(.top, layout == .pad ? 16 : 10)
            .padding(.bottom, layout == .pad ? 16 : 10)
            .frame(maxWidth: .infinity)
            .background(.black.opacity(0.4), ignoresSafeAreaEdges: [.top, .horizontal])
        }
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(MobileTypography.scaled(16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(.white.opacity(0.16))
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close Player")
    }

    // MARK: - Center transport

    private var transport: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            // The view model's answer, which holds while the stream is replaced.
            let isPlaying = fixedSnapshot?.isPlaying ?? (viewModel.playbackIsPaused() == false)
            HStack(spacing: layout.transportSpacing) {
                if showsEpisodeNavigation {
                    transportButton(String(localized: "Previous Episode"), "backward.end.fill", enabled: viewModel.transitionState.canPlayPrevious) {
                        Task { await viewModel.playPreviousEpisode() }
                    }
                }
                transportButton(String(localized: "Skip Backward 10 Seconds"), "gobackward.10") { seek(by: -10) }
                transportButton(
                    isPlaying ? String(localized: "Pause") : String(localized: "Play"),
                    isPlaying ? "pause.fill" : "play.fill",
                    isPrimary: true,
                    action: togglePlayPause
                )
                transportButton(String(localized: "Skip Forward 10 Seconds"), "goforward.10") { seek(by: 10) }
                if showsEpisodeNavigation {
                    transportButton(String(localized: "Next Episode"), "forward.end.fill", enabled: viewModel.transitionState.canPlayNext) {
                        Task { await viewModel.playNextEpisode() }
                    }
                }
            }
        }
    }

    private func transportButton(
        _ title: String,
        _ systemImage: String,
        enabled: Bool = true,
        isPrimary: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let size = isPrimary ? layout.primaryButton : layout.secondaryButton
        return Button {
            onInteract()
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Circle().fill(.black.opacity(isPrimary ? 0.45 : 0.35)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled || (viewModel.player == nil && fixedSnapshot == nil))
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(title)
    }

    // MARK: - Bottom band (pills over the scrubber)

    private var bottomBand: some View {
        VStack(spacing: layout == .pad ? 14 : 10) {
            MobilePlayerPillRow(
                viewModel: viewModel,
                viewModes: viewModes,
                pictureInPicture: pictureInPicture,
                isOffline: isOffline,
                playbackSpeed: $playbackSpeed,
                fullScreen: fullScreen,
                onInteract: onInteract
            )
            .modifier(StepsAside(isAway: showsScrubPreview))
            MobilePlayerTimeline(
                viewModel: viewModel,
                item: item,
                isOffline: isOffline,
                previewWidth: layout.scrubPreviewWidth,
                fixedSnapshot: fixedSnapshot,
                fixedDragTime: fixedDragTime,
                onScrubbing: onScrubbing,
                onPreview: { showsScrubPreview = $0 },
                onSeek: seek(to:)
            )
        }
        .padding(.horizontal, layout.edgePadding)
        .padding(.top, layout == .pad ? 40 : 28)
        .padding(.bottom, layout == .pad ? 18 : 10)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom),
            ignoresSafeAreaEdges: [.bottom, .horizontal]
        )
    }

    // MARK: - Skip intro / credits

    @ViewBuilder private var skipButton: some View {
        HStack {
            Spacer()
            if viewModel.showingSkipButton, let segment = viewModel.currentSegment {
                Button {
                    viewModel.skipCurrentSegment()
                } label: {
                    LiveSkipSegmentPill(
                        segment: segment,
                        accent: MobileColors.accent,
                        foreground: MobileColors.onAccent,
                        metrics: layout == .pad ? .pad : .phone,
                        currentTime: { [weak viewModel] in
                            viewModel?.player?.currentTime().seconds ?? .nan
                        }
                    )
                }
                .buttonStyle(SkipSegmentPillButtonStyle())
                // Without the time left: VoiceOver on it would read each second.
                .accessibilityLabel(SkipSegmentCountdown.label(for: segment.type))
                .padding(.trailing, layout.edgePadding)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut, value: viewModel.showingSkipButton)
        .announces(viewModel.showingSkipButton ? viewModel.currentSegment.map { SkipSegmentCountdown.label(for: $0.type) } : nil)
    }

    // MARK: - Playback actions

    private func togglePlayPause() {
        viewModel.togglePlayPause()
    }

    private func seek(by seconds: Double) {
        viewModel.skip(by: seconds)
    }

    private func seek(to seconds: Double) {
        onInteract()
        viewModel.seek(to: seconds)
    }
}

/// Out of sight and out of reach, but still in place.
private struct StepsAside: ViewModifier {
    let isAway: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isAway ? 0 : 1)
            .allowsHitTesting(!isAway)
            .accessibilityHidden(isAway)
            .animation(.easeOut(duration: 0.15), value: isAway)
    }
}

/// VoiceOver's order through the controls (#943): the title and Close, then
/// play and skip, Skip Intro, the pills and the bar, and last the picture
/// behind them, whose button covers the whole screen.
private struct SpokenGroup: ViewModifier {
    enum Order: Double {
        case bottom = 1, skip, channel, transport, title
    }

    let order: Order

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .contain)
            .accessibilitySortPriority(order.rawValue)
    }
}

/// The series logo (or YouTube channel avatar) for the info bar. A series
/// with no logo shows its name instead of an empty box.
private struct MobileInfoBarArtwork: View {
    let artwork: PlayerInfoBarArtwork
    let seriesName: String?
    let serverID: String?
    let metrics: PlayerInfoBarMetrics

    private var serverURL: URL? {
        guard let serverID else { return nil }
        return SessionManager.shared.servers.first(where: { $0.id == serverID })?.url
    }

    var body: some View {
        switch artwork {
        case .channelAvatar(let seriesId):
            image(seriesId: seriesId, type: "Primary", width: metrics.avatarPixelWidth) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } fallback: {
                Color.clear
            }
        case .seriesLogo(let seriesId):
            image(seriesId: seriesId, type: "Logo", width: metrics.logoPixelWidth) { image in
                image.resizable().aspectRatio(contentMode: .fit)
            } fallback: {
                if let seriesName {
                    Text(seriesName)
                        .modifier(PlayerSeriesNameFont(size: metrics.seriesNameFont))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder
    private func image<Loaded: View, Fallback: View>(
        seriesId: String,
        type: String,
        width: Int,
        @ViewBuilder loaded: @escaping (Image) -> Loaded,
        @ViewBuilder fallback: @escaping () -> Fallback
    ) -> some View {
        if let url = SessionManager.shared.screenClient(forServerID: serverID).syncImageURL(
            itemId: seriesId,
            imageType: type,
            maxWidth: width,
            tag: nil,
            serverURL: serverURL
        ) {
            LazyImage(request: SashimiImagePipeline.request(url: url, serverID: serverID)) { state in
                if let image = state.image {
                    loaded(image)
                } else if state.error != nil {
                    fallback()
                }
            }
            .pipeline(SashimiImagePipeline.shared)
        } else {
            fallback()
        }
    }
}
