import UIKit

/// Who has the remote on Apple's player while the Skip pill may show. Pure,
/// so the rules are tested without a focus engine (#971).
///
/// The pill has it while the transport bar is down, and while AVKit put the
/// bar up by itself (it shows it for the first seconds of playback, so a
/// title that starts inside an intro would otherwise turn Select into
/// Pause). Once the viewer brings the bar up, the remote belongs to AVKit's
/// controls, so Play/Pause, Menu, scrubbing and the round buttons work as
/// they do without a pill; Up past the buttons picks the pill, and Down or
/// Menu hands the remote back.
struct SkipPillFocus: Equatable {
    var pillShows = false {
        didSet { if !pillShows { pickedPill = false } }
    }
    private(set) var barVisible = false
    /// The pill has the remote although the bar is up: the viewer moved up
    /// to it, or AVKit showed the bar without being asked.
    private(set) var pickedPill = false

    var pillOwnsFocus: Bool { pillShows && (!barVisible || pickedPill) }

    /// Menu on the pill with the bar up goes back one step, to the controls,
    /// rather than leaving the player.
    var takesMenu: Bool { pillOwnsFocus && barVisible }

    /// Play/Pause whenever the pill has focus, bar up or down. Nothing else
    /// would get it: the pill is not inside AVKit's controller, so a paused
    /// player could not be resumed.
    var takesPlayPause: Bool { pillOwnsFocus }

    /// Whether a press counts as the viewer asking for the transport bar.
    /// Play/Pause taken by the pill does not: pausing can make AVKit show
    /// its bar a moment later, and that bar must not take the remote from
    /// the pill the viewer is still on.
    func countsAsViewerInput(_ press: UIPress.PressType) -> Bool {
        !(press == .playPause && takesPlayPause)
    }

    /// The transport bar shows or hides. `byViewer` says whether a press or
    /// touch on the remote brought it up.
    mutating func barChanged(visible: Bool, byViewer: Bool) {
        guard visible != barVisible else { return }
        barVisible = visible
        pickedPill = visible && !byViewer
    }

    /// A move the focus engine found nothing for: AVKit keeps focus inside
    /// its own controls, so neither side can reach the other by itself.
    mutating func moveFailed(_ heading: UIFocusHeading) {
        guard pillShows, barVisible else { return }
        if pickedPill, heading.contains(.down) {
            pickedPill = false
        } else if !pickedPill, heading.contains(.up) {
            pickedPill = true
        }
    }

    mutating func handBackToControls() { pickedPill = false }

    /// How long after a press or touch a bar that appears counts as the
    /// viewer's. AVKit reacts within a frame or two; its own showing at the
    /// start of playback comes with no input at all.
    static let viewerInputWindow: TimeInterval = 1

    static func isViewerInput(lastInput: TimeInterval?, now: TimeInterval) -> Bool {
        guard let lastInput else { return false }
        return now - lastInput >= 0 && now - lastInput <= viewerInputWindow
    }

    /// AVKit's progress item covers the whole screen. A failed move from it
    /// is AVKit's cue to move focus to its own round buttons, which it does
    /// right after, so it must not count as leaving the controls.
    static func isFullScreen(_ frame: CGRect, in screen: CGRect) -> Bool {
        guard screen.width > 0, screen.height > 0 else { return false }
        let covered = frame.intersection(screen)
        return covered.width >= screen.width * 0.75 && covered.height >= screen.height * 0.75
    }
}

/// Notes the time of every press and touch on the remote and never
/// recognises, so it takes nothing from AVKit or the pill.
final class RemoteInputWatcher: UIGestureRecognizer {
    private(set) var lastInput: TimeInterval?
    /// Presses that are not the viewer's (see `SkipPillFocus.countsAsViewerInput`).
    var counts: (UIPress.PressType) -> Bool = { _ in true }

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        if presses.contains(where: { counts($0.type) }) {
            lastInput = ProcessInfo.processInfo.systemUptime
        }
        state = .failed
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        lastInput = ProcessInfo.processInfo.systemUptime
        state = .failed
    }

    /// Never stands in another recogniser's way.
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

extension PlayerContainerVC {
    /// Changes who has the remote and moves focus there if that changed.
    func updateSkipPillFocus(_ change: (inout SkipPillFocus) -> Void) {
        let before = skipPillFocus
        change(&skipPillFocus)
        guard skipPillFocus != before else { return }
        // The guide would pull moves between AVKit's controls to the pill.
        skipVC?.setGuideEnabled(skipPillFocus.pillOwnsFocus)
        guard skipPillFocus.pillOwnsFocus != before.pillOwnsFocus else { return }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    /// The transport bar is about to show or hide.
    func transportBarWillChange(visible: Bool) {
        let byViewer = SkipPillFocus.isViewerInput(
            lastInput: remoteInputWatcher.lastInput,
            now: ProcessInfo.processInfo.systemUptime
        )
        updateSkipPillFocus { $0.barChanged(visible: visible, byViewer: byViewer) }
    }

    /// Installs the pill's remote handling for `model`'s player.
    func wireSkipPill(model: PlayerViewModel) {
        installSkipPillFocus()
        // Weak, so nothing on the screen keeps the view model (and its
        // AVPlayer) alive after the viewer leaves.
        skipPillIsPaused = { [weak model] in model?.playbackIsPaused() }
        skipPillSetPaused = { [weak model] paused in
            if paused { model?.pausePlayback() } else { model?.resumePlayback() }
        }
    }

    /// Play/Pause on the pill. Sets the opposite of the state at the press
    /// rather than toggling, and checks once more after the press: should
    /// anything else also act on the same press (AVKit, the system's remote
    /// command), the player still ends up where the viewer asked instead of
    /// toggling twice and appearing to ignore the press.
    func skipPillPlayPausePressed() {
        guard let paused = skipPillIsPaused() else { return }
        let target = !paused
        skipPillSetPaused(target)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.skipPillPlayPauseSettle) { [weak self] in
            self?.settleSkipPillPlayPause(target: target)
        }
    }

    /// How long after the press the state is checked again.
    static let skipPillPlayPauseSettle: TimeInterval = 0.5

    func settleSkipPillPlayPause(target: Bool) {
        guard let paused = skipPillIsPaused(), paused != target else { return }
        skipPillSetPaused(target)
    }

    func installSkipPillFocus() {
        remoteInputWatcher.counts = { [weak self] press in
            self?.skipPillFocus.countsAsViewerInput(press) ?? true
        }
        view.addGestureRecognizer(remoteInputWatcher)
        skipMenuRouter.isActive = { [weak self] in self?.skipPillFocus.takesMenu ?? false }
        view.addGestureRecognizer(skipMenuRouter.recognizer)
        // Recognised as the press begins, like the station presses, which
        // also cancels the press for the responders under the pill.
        let playPause = StationStepRecognizer { [weak self] _ in self?.skipPillPlayPausePressed() }
        playPause.delaysTouchesBegan = false
        playPause.allowedPressTypes = [NSNumber(value: UIPress.PressType.playPause.rawValue)]
        playPause.shouldStep = { [weak self] in self?.skipPillFocus.takesPlayPause ?? false }
        view.addGestureRecognizer(playPause)
        NotificationCenter.default.addObserver(
            self, selector: #selector(focusMoveFailed(_:)),
            name: UIFocusSystem.movementDidFailNotification, object: nil
        )
    }

    @objc private func focusMoveFailed(_ note: Notification) {
        guard let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext else { return }
        // An open transport-bar menu (or the guide) has its own edges.
        guard presentedViewController == nil, playerVC?.presentedViewController == nil else { return }
        if let item = context.previouslyFocusedItem, let screen = view.window?.bounds,
           SkipPillFocus.isFullScreen(windowFrame(of: item), in: screen) {
            return
        }
        updateSkipPillFocus { $0.moveFailed(context.focusHeading) }
    }

    /// A focus item's frame in window coordinates.
    private func windowFrame(of item: UIFocusItem) -> CGRect {
        if let itemView = item as? UIView {
            return itemView.convert(itemView.bounds, to: nil)
        }
        guard let space = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace,
              let window = view.window else { return item.frame }
        return space.convert(item.frame, to: window)
    }
}
