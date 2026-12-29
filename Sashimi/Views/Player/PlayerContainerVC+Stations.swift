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
        installStationVoiceOver(model: model)
    }

    /// With AVKit's controls off, VoiceOver finds nothing on the screen of a
    /// channel (#943). Laid over the picture for it to read; it takes no focus
    /// and no presses, so the remote works as before.
    private func installStationVoiceOver(model: PlayerViewModel) {
        let picture = StationPictureView(frame: view.bounds)
        picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        picture.isUserInteractionEnabled = false
        picture.isStation = { [weak model] in model?.isWatchingStation ?? false }
        picture.spokenLabel = { [weak model] in model?.spokenStation }
        picture.spokenValue = { [weak model] in model?.spokenPause }
        picture.spokenHint = { Self.spokenRemoteHelp }
        picture.spokenActions = { [weak self, weak model] in
            self?.spokenStationActions(isPaused: model?.spokenPause != nil) ?? []
        }
        view.addSubview(picture)
    }
}

/// There for VoiceOver only while a channel plays: everything else has AVKit's
/// controls.
final class StationPictureView: SpokenPictureView {
    override var isAccessibilityElement: Bool {
        get { isStation() }
        set { super.isAccessibilityElement = newValue }
    }
}
