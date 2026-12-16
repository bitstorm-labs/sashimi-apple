import Combine
import SwiftUI
import UIKit

/// Stage 1's mpv screen: the engine's picture, the subtitle overlay above it,
/// and the remote's basic keys. Deliberately minimal; stage 2 replaces it
/// with the real controls. The Apple player screen is untouched.
///
/// The `SubtitleOverlay` is a stage-2 placeholder and draws nothing on mpv:
/// mpv renders its own subtitles, and `SubtitleManager` tracks AVPlayer only.
///
/// Shown while `viewModel.engine` is set. A retry on mpv swaps in a new
/// engine instance, so the surface re-attaches whenever the engine's
/// identity changes, not only when it first appears.
struct MPVPlayerSurface: UIViewControllerRepresentable {
    @ObservedObject var viewModel: PlayerViewModel
    let onDismiss: () -> Void
    /// Reports the engine's `hasRenderedFirstFrame`, which holds the loading
    /// cover until the picture is up (as AVKit's `isReadyForDisplay` does).
    var onReadyForDisplay: (Bool) -> Void = { _ in }

    init(viewModel: PlayerViewModel, onDismiss: @escaping () -> Void, onReadyForDisplay: @escaping (Bool) -> Void = { _ in }) {
        self.viewModel = viewModel
        self.onDismiss = onDismiss
        self.onReadyForDisplay = onReadyForDisplay
    }

    func makeUIViewController(context: Context) -> MPVPlayerViewController {
        MPVPlayerViewController(viewModel: viewModel)
    }

    func updateUIViewController(_ controller: MPVPlayerViewController, context: Context) {
        controller.onDismiss = onDismiss
        controller.onReadyForDisplay = onReadyForDisplay
        controller.show(engine: viewModel.engine, subtitles: viewModel.subtitleManager)
    }
}

final class MPVPlayerViewController: UIViewController {
    private let viewModel: PlayerViewModel
    var onDismiss: () -> Void = {}
    var onReadyForDisplay: (Bool) -> Void = { _ in }

    /// The engine's host view goes in here, under the subtitles.
    private let videoContainer = UIView()
    private var subtitleHost: UIHostingController<SubtitleOverlay>?
    private weak var attachedEngine: (any PlaybackEngine)?
    private var firstFrameCancellable: AnyCancellable?

    /// Matches the lock-screen/remote-command skip (`PlayerViewModel+RemoteCommands`).
    private static let skipSeconds: Double = 15

    init(viewModel: PlayerViewModel) {
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = FocusableView()
        view.backgroundColor = .black
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        videoContainer.frame = view.bounds
        videoContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        videoContainer.backgroundColor = .black
        view.addSubview(videoContainer)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Nothing else on this screen takes focus; the view does, so the
        // remote's presses reach `pressesBegan` below.
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [view] }

    func show(engine: (any PlaybackEngine)?, subtitles: SubtitleManager) {
        loadViewIfNeeded()
        showSubtitles(subtitles)
        // A nil engine with no AVPlayer leaves the playing phase, so
        // PlayerView tears this surface down; the identity check only
        // matters when one engine is swapped straight for another.
        guard let engine, engine !== attachedEngine else { return }
        attachedEngine = engine
        engine.attach(to: videoContainer)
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
        view.addSubview(host.view)
        host.didMove(toParent: self)
        subtitleHost = host
    }

    // MARK: Remote

    private enum Action { case toggle, skip(Double), dismiss }

    private static func action(for type: UIPress.PressType) -> Action? {
        switch type {
        case .select, .playPause: return .toggle
        case .leftArrow: return .skip(-skipSeconds)
        case .rightArrow: return .skip(skipSeconds)
        case .menu: return .dismiss
        default: return nil
        }
    }

    /// Presses this screen handles, so none of them also reaches the
    /// presentation (an unhandled Menu would close the cover a second way).
    private func unhandled(_ presses: Set<UIPress>) -> Set<UIPress> {
        presses.filter { Self.action(for: $0.type) == nil }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses {
            guard let action = Self.action(for: press.type) else { continue }
            perform(action)
        }
        let rest = unhandled(presses)
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = unhandled(presses)
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = unhandled(presses)
        if !rest.isEmpty { super.pressesChanged(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = unhandled(presses)
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }

    private func perform(_ action: Action) {
        switch action {
        case .dismiss:
            onDismiss()
        case .toggle:
            guard let engine = viewModel.engine else { return }
            _ = viewModel.toggleEnginePlayback(engine)
        case .skip(let delta):
            guard let engine = viewModel.engine else { return }
            _ = viewModel.skipEngine(engine, by: delta)
        }
    }
}

/// The screen's only focusable thing, so presses are delivered to it (and
/// up the responder chain to the controller) rather than nowhere.
private final class FocusableView: UIView {
    override var canBecomeFocused: Bool { true }
}
