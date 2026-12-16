import SwiftUI
import UIKit

/// When the Skip Intro/Credits pill shows on the mpv screen, and when it may
/// hold focus. Pure, so the rules are tested without a focus engine.
enum MPVOverlayRules {
    /// Over the picture and the bar; never over a scrub or the top row (the
    /// pill would sit on the preview or compete with a menu), and never on
    /// a channel, which has no skip.
    static func showsSkipPill(showingSkipButton: Bool, level: MPVControlsState.Level, isStation: Bool) -> Bool {
        showingSkipButton && !isStation && skipPillTakesFocus(level: level)
    }

    /// Only while `.hidden` or `.bar`: the top row and a scrub own focus.
    static func skipPillTakesFocus(level: MPVControlsState.Level) -> Bool {
        level == .hidden || level == .bar
    }
}

/// Skip Intro/Credits and stations on the mpv screen, reusing the Apple
/// screen's pieces: today's `SkipButtonViewController`, `StationOverlay`
/// and `StationControlsHost`. Up Next and the playback notice need nothing
/// here: `PlayerView` draws both over either engine.
extension MPVPlayerViewController {
    func installOverlays() {
        let station = UIHostingController(rootView: StationOverlay(viewModel: viewModel, controlsVisible: false))
        station.view.backgroundColor = .clear
        station.view.isUserInteractionEnabled = false
        station.view.frame = view.bounds
        station.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(station)
        // Above the picture and subtitles, under the bar.
        view.insertSubview(station.view, belowSubview: barAnchor)
        station.didMove(toParent: self)
        stationOverlayHost = station

        let skip = SkipButtonViewController()
        // Weak, as on the Apple screen: the pill must not keep the view
        // model (and with it the engine) alive. The bar follows the skip
        // now, as it does an arrow's.
        skip.onSkip = { [weak self] in
            guard let self, let target = self.viewModel.skipCurrentSegment() else { return }
            self.noteSeek(to: target)
        }
        skip.view.frame = view.bounds
        skip.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        skip.view.isHidden = true
        addChild(skip)
        view.addSubview(skip.view)
        skip.didMove(toParent: self)
        skipVC = skip
        transport.onContentHeight = { [weak self] _ in self?.liftSkipPill() }

        wireStationControls(
            model: viewModel,
            controlsVisible: { [weak self] in self.map { $0.controls.level != .hidden } ?? true },
            onExit: { [weak self] in self?.exitOnce() }
        )
    }

    var skipPillShows: Bool { skipVC.map { !$0.view.isHidden } ?? false }

    /// `SkipButtonViewController` pins the pill this far above the safe
    /// area's bottom (today's spot, kept on the hidden screen).
    private static let skipPillBottomInset: CGFloat = 80
    /// Between the pill and the buttons above the progress line.
    private static let skipPillGap: CGFloat = 24

    /// The top of the bar's controls (the buttons over the progress and
    /// time lines), in the host view's coordinates.
    var barContentTop: CGFloat {
        let measured = transport.contentHeight
        let height = measured > 0 ? measured : MPVTransportBar.estimatedContentHeight
        return view.safeAreaLayoutGuide.layoutFrame.maxY - MPVTransportBar.contentBottomPadding - height
            - MPVTopRow.gapAboveBar - MPVTopRow.buttonSize
    }

    /// With the bar up the pill rides above its buttons, right-aligned; with the bar down it is back in today's spot. Moved by
    /// the pill's own safe area, so `SkipButtonViewController` (shared with
    /// the Apple screen) is unchanged. Animated with the bar's 0.25 s fade.
    func liftSkipPill() {
        guard isViewLoaded, let skipVC else { return }
        let safeBottom = view.safeAreaLayoutGuide.layoutFrame.maxY
        let lift = controls.level == .bar
            ? max(Self.skipPillGap + safeBottom - barContentTop - Self.skipPillBottomInset, 0)
            : 0
        guard skipVC.additionalSafeAreaInsets.bottom != lift else { return }
        let apply = {
            skipVC.additionalSafeAreaInsets.bottom = lift
            skipVC.view.layoutIfNeeded()
        }
        if skipVC.view.isHidden || view.window == nil {
            apply()
        } else {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState], animations: apply)
        }
    }

    /// Shows or hides the pill and the station overlay for the view model
    /// and the controls' level. Focus moves only when the pill comes or
    /// goes: to it while it shows, back to the bar (or row) once it leaves.
    func refreshOverlays() {
        guard isViewLoaded, let skipVC else { return }
        let level = controls.level
        let isStation = viewModel.isWatchingStation
        let segment = viewModel.currentSegment
        let shows = segment != nil && MPVOverlayRules.showsSkipPill(
            showingSkipButton: viewModel.showingSkipButton, level: level, isStation: isStation)

        let controlsVisible = level != .hidden
        if let stationOverlayHost, stationOverlayHost.rootView.controlsVisible != controlsVisible {
            stationOverlayHost.rootView = StationOverlay(viewModel: viewModel, controlsVisible: controlsVisible)
        }

        liftSkipPill()
        if shows, let segment {
            skipVC.update(segment: segment) { [weak viewModel] in viewModel?.currentPlaybackSeconds() ?? .nan }
        }
        // `showsSkipPill` holds only where the pill may take focus, so a
        // pill on screen always owns it.
        guard shows == skipVC.view.isHidden else { return }
        skipVC.view.isHidden = !shows
        skipVC.setGuideEnabled(shows)
        if !shows { skipVC.update(segment: nil) }
        skipPillOwnsFocus = shows
        syncFocus()
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }
}
