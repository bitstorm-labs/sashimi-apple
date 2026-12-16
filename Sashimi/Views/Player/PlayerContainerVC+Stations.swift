import UIKit

/// The remote while a station plays. AVKit's transport bar is off for
/// channels (see `TVPlayerView.showsAVKitControls`), so every press a channel
/// uses is handled by `StationControlsHost`, shared with the mpv screen.
extension PlayerContainerVC: StationControlsHost {
    /// Connect the channel presses to the playing view model.
    func wireStationControls(coordinator: TVPlayerView.Coordinator, model: PlayerViewModel, onExit: @escaping () -> Void) {
        wireStationControls(
            model: model,
            controlsVisible: { [weak coordinator] in coordinator?.controlsVisible ?? true },
            onExit: onExit
        )
    }
}
