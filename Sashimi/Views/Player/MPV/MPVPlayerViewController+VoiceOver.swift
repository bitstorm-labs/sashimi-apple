import UIKit

/// Focusable so the remote's presses are delivered to it (and up the
/// responder chain to the controller) rather than nowhere.
///
/// It is also what VoiceOver is on while the picture or the bar has focus
/// (#943): one stop with the title, and the position to swipe up and down
/// on. The position is only looked up when VoiceOver asks, so it isn't read
/// out again as the title plays.
final class MPVBarAnchor: SpokenPictureView {
    var focusAllowed = true
    override var canBecomeFocused: Bool { focusAllowed }

    var onAdjust: (MPVControlsState.Input) -> Void = { _ in }

    /// A channel has no position to move.
    override var accessibilityTraits: UIAccessibilityTraits {
        get { isStation() ? .none : .adjustable }
        set { super.accessibilityTraits = newValue }
    }

    override func accessibilityIncrement() { onAdjust(.right) }
    override func accessibilityDecrement() { onAdjust(.left) }
}

/// What VoiceOver reads for the picture. Looked up when it asks.
class SpokenPictureView: UIView {
    var isStation: () -> Bool = { false }
    var spokenLabel: () -> String? = { nil }
    var spokenValue: () -> String? = { nil }
    var spokenHint: () -> String? = { nil }
    var spokenActions: () -> [UIAccessibilityCustomAction] = { [] }

    override var accessibilityLabel: String? {
        get { spokenLabel() }
        set { super.accessibilityLabel = newValue }
    }

    override var accessibilityValue: String? {
        get { spokenValue() }
        set { super.accessibilityValue = newValue }
    }

    override var accessibilityHint: String? {
        get { spokenHint() }
        set { super.accessibilityHint = newValue }
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get { spokenActions() }
        set { super.accessibilityCustomActions = newValue }
    }
}

extension MPVPlayerViewController {
    func installVoiceOver() {
        barAnchor.isAccessibilityElement = true
        barAnchor.isStation = { [weak self] in self?.viewModel.isWatchingStation ?? false }
        barAnchor.spokenLabel = { [weak self] in
            if let self, self.viewModel.isWatchingStation { return self.viewModel.spokenStation }
            let item = self?.viewModel.currentItem
            let title = item.map { $0.type == .episode ? SpokenText.episode($0) : $0.displayTitle }
            return [item?.seriesName, title, String(localized: "Playback position")].compactMap { $0 }.joined(separator: ", ")
        }
        barAnchor.spokenValue = { [weak self] in
            guard let self else { return nil }
            return self.viewModel.isWatchingStation ? self.viewModel.spokenPause : self.spokenPosition
        }
        // The picture and sound under the clock.
        barAnchor.spokenHint = { [weak self] in
            guard let self else { return nil }
            return self.viewModel.isWatchingStation ? Self.spokenRemoteHelp : self.viewModel.playingBadges.spoken
        }
        // An arrow's ten seconds, and like them quick ones add up. With no
        // known length there is nothing to move along.
        barAnchor.onAdjust = { [weak self] input in
            guard let self, !self.viewModel.isWatchingStation, (self.viewModel.playbackDurationSeconds() ?? 0) > 0 else { return }
            self.send(input)
        }
        // Swiping up and down moves the position, so the way up to the
        // buttons is offered as an action too.
        barAnchor.spokenActions = { [weak self] in
            guard let self else { return [] }
            if self.viewModel.isWatchingStation { return self.spokenStationActions(isPaused: self.viewModel.spokenPause != nil) }
            return [UIAccessibilityCustomAction(name: String(localized: "Show Playback Controls")) { [weak self] _ in
                self?.showTopRow() ?? false
            }]
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(voiceOverChanged),
            name: UIAccessibility.voiceOverStatusDidChangeNotification, object: nil
        )
    }

    private var spokenPosition: String {
        let value = SpokenText.position(controls.position, of: controls.duration)
        return viewModel.playbackIsPaused() == true ? "\(value), \(String(localized: "Paused"))" : value
    }

    /// Up once brings the bar, up again goes to its buttons.
    private func showTopRow() -> Bool {
        guard !viewModel.isWatchingStation else { return false }
        if controls.level == .hidden { send(.up) }
        if controls.level == .bar { send(.up) }
        return true
    }

    @objc private func voiceOverChanged() {
        restartIdle()
    }
}
