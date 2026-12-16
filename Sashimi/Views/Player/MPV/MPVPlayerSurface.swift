import SwiftUI

/// The mpv screen in SwiftUI: wraps `MPVPlayerViewController`, which draws
/// the picture, subtitles and Sashimi's transport bar and owns the remote.
/// The Apple player screen is untouched.
///
/// Shown while `viewModel.engine` is set; every update hands the host the
/// current engine, which it re-attaches to when the instance changes.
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
        MPVPlayerViewController(viewModel: viewModel, onDismiss: onDismiss)
    }

    func updateUIViewController(_ controller: MPVPlayerViewController, context: Context) {
        controller.onDismiss = onDismiss
        controller.onReadyForDisplay = onReadyForDisplay
        controller.show(engine: viewModel.engine, subtitles: viewModel.subtitleManager)
        // The Skip pill and the station overlay follow the view model now,
        // not on the next tick.
        controller.refreshOverlays()
    }
}
