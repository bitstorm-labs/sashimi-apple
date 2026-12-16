import SwiftUI
import UIKit

/// A player screen that a station can play on: the Apple screen
/// (`PlayerContainerVC`) and the mpv screen (`MPVPlayerViewController`).
/// Both get the same remote while a channel plays: up and down flip the
/// station, left and right open the guide, a click shows the banner, a hold
/// opens the options, Play/Pause pauses behind live, Menu leaves.
@MainActor
protocol StationControlsHost: UIViewController {
    var canStepStation: () -> Bool { get set }
    var onStationStep: (Int) -> Void { get set }
    var onStationInfo: () -> Void { get set }
    var onStationPlayPause: () -> Void { get set }
    var onStationOptions: () -> Void { get set }
    var onStationExit: () -> Void { get set }
    var onStationGuide: () -> Void { get set }
}

extension StationControlsHost {
    /// Connects the channel presses to `model`. `controlsVisible` says
    /// whether the screen's own controls are up, which keep the arrows.
    func wireStationControls(model: PlayerViewModel, controlsVisible: @escaping () -> Bool, onExit: @escaping () -> Void) {
        canStepStation = { [weak model] in
            guard let model else { return false }
            return model.isWatchingStation && !controlsVisible() && !model.showingSkipButton
        }
        onStationStep = { [weak model] delta in
            guard let model else { return }
            Task { await model.changeStation(by: delta) }
        }
        onStationInfo = { [weak model] in
            guard let model else { return }
            // A click toggles the bar, except while paused, when it stays up.
            if let banner = model.stationBanner, !banner.isPaused {
                model.dismissStationBanner(banner.id)
            } else {
                Task { await model.announceStation() }
            }
        }
        onStationPlayPause = { [weak model] in
            model?.toggleStationPause()
        }
        onStationOptions = { [weak self, weak model] in
            guard let self, let model else { return }
            StationOptions.present(from: self, model: model)
        }
        onStationExit = onExit
        onStationGuide = { [weak self, weak model] in
            guard let self, let model else { return }
            self.presentStationGuide(model: model)
        }
        installStationFlipping()
    }

    /// The guide over the live picture, the way a cable box opens it: the
    /// channel keeps playing behind; an airing pick tunes it here.
    private func presentStationGuide(model: PlayerViewModel) {
        guard presentedViewController == nil else { return }
        model.dismissStationBannerNow()
        // Weak: the presentation owns the controller; a strong capture here
        // would be a cycle through its own root view.
        weak var host: UIHostingController<GuideView>?
        let guide = GuideView(
            onTuneStation: { id in
                host?.dismiss(animated: true)
                Task { await model.tuneStation(id: id) }
            },
            onClose: { host?.dismiss(animated: true) }
        )
        let controller = UIHostingController(rootView: guide)
        controller.modalPresentationStyle = .overFullScreen
        controller.view.backgroundColor = .clear
        host = controller
        present(controller, animated: true)
    }

    /// Every press a channel uses, taken before the screen's own handling
    /// sees it, and only while `canStepStation` says a channel owns the
    /// remote. Left and right are swallowed so they cannot seek a live
    /// channel.
    private func installStationFlipping() {
        let active: () -> Bool = { [weak self] in self?.canStepStation() ?? false }
        let presses: [(UIPress.PressType, Int)] = [
            // Up is channel up — the next station down the guide — as on a cable remote and on Roku.
            (.upArrow, 1), (.downArrow, -1), (.leftArrow, 4), (.rightArrow, 4), (.playPause, 2), (.menu, 3)
        ]
        for (type, delta) in presses {
            let press = StationStepRecognizer { [weak self] delta in self?.stationStep(delta) }
            press.delaysTouchesBegan = false
            press.allowedPressTypes = [NSNumber(value: type.rawValue)]
            press.delta = delta
            press.shouldStep = active
            view.addGestureRecognizer(press)
        }
        let select = StationSelectRecognizer { [weak self] kind in
            switch kind {
            case .click: self?.onStationInfo()
            case .hold: self?.onStationOptions()
            }
        }
        select.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        select.isActive = active
        view.addGestureRecognizer(select)
    }

    private func stationStep(_ delta: Int) {
        switch delta {
        case -1, 1: onStationStep(delta)
        case 2: onStationPlayPause()
        case 3: onStationExit()
        case 4: onStationGuide()
        default: break
        }
    }
}
