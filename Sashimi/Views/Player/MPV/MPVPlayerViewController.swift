import Combine
import SwiftUI
import UIKit

/// The mpv screen's UIKit host: the engine's picture, the subtitle overlay
/// above it, the transport bar on top, and every remote input. Presses and
/// the touch-surface pan go into `MPVControlsState`, which decides what they
/// do; this controller only performs the effect, through `PlayerViewModel`
/// (never an engine type), so another engine can replace mpv untouched.
///
/// On direct play mpv renders subtitles itself and the `SubtitleOverlay`
/// stays empty. On a server transcode (which carries no subtitle) a text
/// track is drawn by the overlay, with `SubtitleManager` following the
/// engine's clock (`PlayerViewModel.loadEngineSubtitleOverlay`).
///
/// A retry on mpv swaps in a new engine instance, so the host re-attaches
/// whenever the engine's identity changes, not only when it first appears.
final class MPVPlayerViewController: UIViewController, StationControlsHost {
    let viewModel: PlayerViewModel
    var onDismiss: () -> Void
    var onReadyForDisplay: (Bool) -> Void = { _ in }

    /// The engine's host view goes in here, under the subtitles.
    private let videoContainer = UIView()
    private var subtitleHost: UIHostingController<SubtitleOverlay>?
    /// The screen's one focusable view, holding the bar. Presses reach this
    /// controller up the responder chain from it.
    let barAnchor = FocusableView()
    private weak var attachedEngine: (any PlaybackEngine)?
    private var firstFrameCancellable: AnyCancellable?

    /// The extensions (`+TopRow`) open and close menus on it.
    var controls = MPVControlsState(duration: 0, position: 0)
    let transport = MPVTransportModel()
    /// The top row and its open menu (mockups 1 and 3).
    let topRow = MPVTopRowModel()
    var topRowHost: UIHostingController<MPVTopRow>?
    /// Whether focus was last sent to the top row (vs the bar).
    var rowOwnsFocus = false
    /// The row's SwiftUI focus is on a tab (not a menu row, not outside the
    /// row), as `MPVTopRow` reports it (`barTakesFocus`).
    var focusIsOnTab = false
    let viewModes: VideoViewModeStore
    let panRecognizer = UIPanGestureRecognizer()
    /// A light tap on the touch surface (not a click): shows the controls.
    let tapRecognizer = UITapGestureRecognizer()
    /// Menu, at every level, into `send(.menu)` ahead of the presentation's
    /// own Menu dismissal (`MPVMenuPressRouter`).
    private(set) lazy var menuRouter = MPVMenuPressRouter { [weak self] in self?.send(.menu) }
    /// The scrub preview's thumbnails, from the server behind the view model.
    let trickplay: MPVTrickplayLoader
    /// The trickplay resolution picked for an item and source, so the 0.5 s
    /// tick doesn't search the item's map again.
    private var trickplayChoice: (key: String, info: TrickplayInfo?)?
    private var isPreviewing = false
    private let idleDelay: Duration
    private var idleTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    /// Where the seek in flight is going. mpv reports no time while it
    /// seeks (and the view model's clock is then the pre-seek time), so a
    /// quick second skip and the bar build on this. Cleared once the engine
    /// reports a time again: the seek has landed.
    private var pendingSeekTarget: Double?
    /// Menu leaves once; a second press during the dismiss animation is ignored.
    private var hasExited = false
    /// Whether playback was paused at the last refresh, to see a pause made
    /// from outside the screen (the iPhone Remote, a TV remote over HDMI).
    /// Whether the engine's subtitles were last told to clear the controls.
    private var subtitlesLifted = false
    /// Starts true: a title still loading reads as paused, and must not
    /// bring the controls up.
    private var lastSeenPaused = true

    // Skip Intro/Credits and stations (`+Overlays`).
    /// Today's Skip pill, as the Apple screen embeds it.
    var skipVC: SkipButtonViewController?
    /// The station's banner or mark over the picture.
    var stationOverlayHost: UIHostingController<StationOverlay>?
    /// Whether the pill is up and the one thing focus may land on.
    var skipPillOwnsFocus = false
    var canStepStation: () -> Bool = { false }
    var onStationStep: (Int) -> Void = { _ in }
    var onStationInfo: () -> Void = {}
    var onStationPlayPause: () -> Void = {}
    var onStationOptions: () -> Void = {}
    var onStationExit: () -> Void = {}
    var onStationGuide: () -> Void = {}

    // Touch-surface pan: which way it is going and how far it had moved.
    private enum PanAxis { case horizontal, vertical }
    private var panAxis: PanAxis?
    private var lastPanX: CGFloat = 0
    private static let panAxisThreshold: CGFloat = 20
    private static let swipeThreshold: CGFloat = 80

    init(viewModel: PlayerViewModel, onDismiss: @escaping () -> Void,
         idleDelay: Duration = .seconds(MPVControlsState.idleHide),
         viewModes: VideoViewModeStore = .shared) {
        self.viewModel = viewModel
        self.viewModes = viewModes
        self.onDismiss = onDismiss
        self.idleDelay = idleDelay
        trickplay = MPVTrickplayLoader(client: viewModel.client)
        super.init(nibName: nil, bundle: nil)
        installDisplayCriteria()
    }

    required init?(coder: NSCoder) { nil }

    var controlsLevel: MPVControlsState.Level { controls.level }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        videoContainer.frame = view.bounds
        videoContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        videoContainer.backgroundColor = .black
        view.addSubview(videoContainer)

        barAnchor.frame = view.bounds
        barAnchor.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        barAnchor.backgroundColor = .clear
        view.addSubview(barAnchor)
        let bar = UIHostingController(rootView: MPVTransportBar(model: transport, preview: trickplay, viewModel: viewModel))
        bar.view.backgroundColor = .clear
        bar.view.isUserInteractionEnabled = false
        bar.view.frame = barAnchor.bounds
        bar.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(bar)
        barAnchor.addSubview(bar.view)
        bar.didMove(toParent: self)
        installTopRow()
        installOverlays()

        panRecognizer.addTarget(self, action: #selector(handlePan(_:)))
        view.addGestureRecognizer(panRecognizer)
        tapRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        tapRecognizer.allowedPressTypes = []
        tapRecognizer.cancelsTouchesInView = false
        tapRecognizer.addTarget(self, action: #selector(handleTap))
        view.addGestureRecognizer(tapRecognizer)
        menuRouter.isActive = { [weak self] in !(self?.canStepStation() ?? false) }
        view.addGestureRecognizer(menuRouter.recognizer)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        startTicking()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        tickTask?.cancel()
        idleTask?.cancel()
    }

    /// Default focus is the transport bar; the top row while the state is there.
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if rowOwnsFocus, let topRowHost { return [topRowHost] }
        if skipPillOwnsFocus, let skipVC { return [skipVC.view] }
        return [barAnchor]
    }

    /// Keeps the state in step with real focus: focus that reached the bar
    /// from the top row (a swipe down; only possible with no menu open) is
    /// the same as pressing down there.
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        guard context.nextFocusedView === barAnchor, case .topRow(open: nil) = controls.level else { return }
        DispatchQueue.main.async { [weak self] in self?.send(.down) }
    }

    func show(engine: (any PlaybackEngine)?, subtitles: SubtitleManager) {
        loadViewIfNeeded()
        showSubtitles(subtitles)
        // A nil engine with no AVPlayer leaves the playing phase, so
        // PlayerView tears this surface down; the identity check only
        // matters when one engine is swapped straight for another.
        guard let engine, engine !== attachedEngine else { return }
        attachedEngine = engine
        pendingSeekTarget = nil
        // A new engine starts with its subtitles in the usual spot.
        subtitlesLifted = false
        engine.attach(to: videoContainer)
        engine.apply(viewMode: viewModes.activeMode)
        // Delivered on the next turn of the main queue: the publisher emits
        // on subscribe, inside SwiftUI's update, where state must not change.
        firstFrameCancellable = engine.statePublisher
            .map(\.hasRenderedFirstFrame)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ready in self?.onReadyForDisplay(ready) }
    }

    private func showSubtitles(_ manager: SubtitleManager) {
        if let subtitleHost {
            if subtitleHost.rootView.manager !== manager {
                subtitleHost.rootView = SubtitleOverlay(manager: manager)
            }
            return
        }
        let host = UIHostingController(rootView: SubtitleOverlay(manager: manager))
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(host)
        // Above the picture, under the bar.
        view.insertSubview(host.view, aboveSubview: videoContainer)
        host.didMove(toParent: self)
        subtitleHost = host
    }

    // MARK: Inputs

    /// One remote input: the state machine decides, this performs.
    func send(_ input: MPVControlsState.Input) {
        let wasVisible = controls.level != .hidden
        syncFromViewModel()
        let effect = controls.handle(input)
        perform(effect)
        afterStateChange()
        if !wasVisible, controls.level != .hidden, isViewLoaded {
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
    }

    func afterStateChange() {
        publish()
        restartIdle()
        // Before the focus sync: the pill leaving or coming back changes
        // who may take focus.
        refreshOverlays()
        syncFocus()
    }

    private func perform(_ effect: MPVControlsState.Effect) {
        switch effect {
        case .none:
            break
        case .togglePlayPause:
            switch viewModel.playbackIsPaused() {
            case true?: viewModel.resumePlayback()
            case false?: viewModel.pausePlayback()
            case nil: break
            }
        case .skip(by: let delta):
            guard let base = seekBase() else { return }
            seek(to: base + delta)
        case .seek(to: let target):
            seek(to: target)
        case .resume(seekingTo: let target):
            if let target { seek(to: target) }
            if viewModel.playbackIsPaused() == true { viewModel.resumePlayback() }
        case .exit:
            exitOnce()
        }
    }

    /// Menu at the top level, or a station's Menu: whichever comes first.
    func exitOnce() {
        idleTask?.cancel()
        guard !hasExited else { return }
        hasExited = true
        onDismiss()
    }

    private func seekBase() -> Double? {
        pendingSeekTarget ?? viewModel.currentPlaybackSeconds()
    }

    /// Clamped to the title; with no known length only to 0.
    private func seek(to seconds: Double) {
        guard let engine = viewModel.engine, seconds.isFinite else { return }
        var target = max(seconds, 0)
        if controls.duration > 0 { target = min(target, controls.duration) }
        pendingSeekTarget = target
        controls.position = target
        engine.seek(to: target)
    }

    /// Only the bar times out; a scrub or an open menu waits for the user.
    private func restartIdle() {
        idleTask?.cancel()
        guard controls.level == .bar else { return }
        idleTask = Task { [weak self, idleDelay] in
            try? await Task.sleep(for: idleDelay)
            guard !Task.isCancelled else { return }
            self?.send(.idle)
        }
    }

    // MARK: View-model sync

    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                // Ends with the controller rather than ticking on for nothing.
                guard self?.refresh() != nil else { return }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// Keeps the state machine's position and length current (a scrub
    /// starts from them) and the bar's text while it shows. Runs every
    /// 0.5 s while the screen is up; tests call it directly.
    func refresh() {
        let before = controls.level
        syncFromViewModel()
        // As on Apple's player: a pause from outside brings the controls up.
        let paused = viewModel.playbackIsPaused() == true
        defer { lastSeenPaused = paused }
        // Not at the end: mpv holds the last frame paused while Up Next shows.
        if paused, !lastSeenPaused, controls.level == .hidden,
           viewModel.engine?.state.didEnd != true {
            return send(.tap)
        }
        // The view model moved the state (a station tuned in).
        guard controls.level == before else { return afterStateChange() }
        if controls.level != .hidden { publish() }
        refreshOverlays()
    }

    private func syncFromViewModel() {
        let duration = viewModel.playbackDurationSeconds() ?? 0
        controls.duration = duration.isFinite ? max(duration, 0) : 0
        controls.stationsActive = viewModel.isWatchingStation
        if viewModel.engine?.state.time != nil { pendingSeekTarget = nil }
        if let position = pendingSeekTarget ?? viewModel.currentPlaybackSeconds(), position.isFinite {
            controls.position = position
        }
    }

    func publish() {
        let lifted = controls.level != .hidden
        if lifted != subtitlesLifted {
            subtitlesLifted = lifted
            viewModel.engine?.liftSubtitles(lifted)
        }
        assign(\.level, controls.level)
        assign(\.position, controls.position)
        assign(\.duration, controls.duration)
        assign(\.rate, viewModel.engine?.rate ?? 1)
        assign(\.chapters, viewModel.engine?.state.chapters ?? [])
        assign(\.item, viewModel.currentItem)
        assign(\.isPaused, viewModel.playbackIsPaused() == true)
        transport.now = Date()
        publishTopRow()
        if case .scrubbing(let head) = controls.level {
            isPreviewing = true
            updatePreview(head: head)
        } else if isPreviewing {
            isPreviewing = false
            trickplay.endScrub()
        }
    }

    /// Points the loader at the playing title and source (a no-op while they
    /// stay the same) and asks for the head's thumbnail.
    private func updatePreview(head: Double) {
        let item = viewModel.currentItem
        let sourceId = viewModel.currentMediaSource?.id ?? item?.id
        let key = "\(item?.id ?? "")|\(sourceId ?? "")"
        if trickplayChoice?.key != key {
            trickplayChoice = (key, item.flatMap { TrickplayChoice.info(for: $0, mediaSourceId: sourceId) })
        }
        trickplay.configure(itemId: item?.id, mediaSourceId: sourceId, info: trickplayChoice?.info)
        trickplay.show(headSeconds: head)
    }

    private func assign<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<MPVTransportModel, Value>, _ value: Value) {
        if transport[keyPath: keyPath] != value { transport[keyPath: keyPath] = value }
    }

    // MARK: Remote

    /// Presses go to `send` unless the top row owns them (`takes`); those,
    /// and buttons this screen has no input for, continue up the chain, and
    /// so do their later phases, so a forwarded press is never left half
    /// delivered. Nothing handled here also reaches the presentation (an
    /// unhandled Menu would close the cover a second way).
    private var forwarded = Set<UIPress>()

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = Set<UIPress>()
        for press in presses {
            // Menu is the router's (`menuRouter`); here it is only kept from
            // going up the chain, so it can't close the cover a second way.
            if press.type == .menu, menuRouter.isActive() { continue }
            guard let input = MPVControlsState.Input(press: press.type), takes(input) else {
                rest.insert(press)
                continue
            }
            send(input)
        }
        forwarded.formUnion(rest)
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.intersection(forwarded)
        forwarded.subtract(presses)
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.intersection(forwarded)
        if !rest.isEmpty { super.pressesChanged(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.intersection(forwarded)
        forwarded.subtract(presses)
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }
}

// Same file: these read the controller's private seek and pan state.
extension MPVPlayerViewController {
    /// On the top row the focus engine and the row's buttons own the arrows
    /// and select; this screen keeps Menu (one level back), Play/Pause
    /// (toggles playback, menus stay) and down from a tab with no menu open
    /// (back to the bar).
    func takes(_ input: MPVControlsState.Input) -> Bool {
        // Select on the focused Skip pill is the pill's own (its button).
        if input == .select, skipPillOwnsFocus { return false }
        guard case .topRow(let open) = controls.level else { return true }
        return input == .menu || input == .playPause || (input == .down && open == nil)
    }

    /// A seek made elsewhere (the Skip pill): the bar and the next skip
    /// build on its target until the engine reports a time again.
    func noteSeek(to target: Double) {
        guard target.isFinite else { return }
        pendingSeekTarget = target
        controls.position = target
        if controls.level != .hidden { publish() }
    }

    @objc private func handleTap() { send(.tap) }

    /// Horizontal movement scrubs, fed as deltas of the view's width; a
    /// vertical swipe is up or down once it ends.
    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        let translation = pan.translation(in: view)
        switch pan.state {
        case .began:
            panAxis = nil
            lastPanX = 0
        case .changed:
            if panAxis == nil, hypot(translation.x, translation.y) > Self.panAxisThreshold {
                panAxis = abs(translation.x) >= abs(translation.y) ? .horizontal : .vertical
            }
            guard panAxis == .horizontal else { return }
            let delta = translation.x - lastPanX
            lastPanX = translation.x
            send(.pan(fraction: Double(delta / max(view.bounds.width, 1))))
        case .ended:
            if panAxis == .vertical, abs(translation.y) > Self.swipeThreshold {
                send(translation.y < 0 ? .up : .down)
            }
            panAxis = nil
        default:
            panAxis = nil
        }
    }
}

extension MPVControlsState.Input {
    /// The remote's buttons this screen has an input for.
    init?(press type: UIPress.PressType) {
        switch type {
        case .select: self = .select
        case .playPause: self = .playPause
        case .menu: self = .menu
        case .upArrow: self = .up
        case .downArrow: self = .down
        case .leftArrow: self = .left
        case .rightArrow: self = .right
        default: return nil
        }
    }
}

/// Focusable so the remote's presses are delivered to it (and up the
/// responder chain to the controller) rather than nowhere.
final class FocusableView: UIView {
    var focusAllowed = true
    override var canBecomeFocused: Bool { focusAllowed }
}
