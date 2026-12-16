import UIKit

/// Routes the remote's Menu press into the mpv screen's state machine, and
/// only there.
///
/// Overriding `pressesBegan` is not enough. A press goes to every gesture
/// recognizer on the focused view and its ancestors before (and regardless
/// of) the responder chain, and the presentation the player sits in has
/// one for Menu: the full-screen cover's `UITransitionView` carries a
/// `UITapGestureRecognizer` for `.menu` whose delegate is
/// `_UIOverFullscreenPresentationController`, and SwiftUI's hosting view
/// above the surface another that includes `.menu`. They dismissed the
/// cover on every Menu while the state machine only stepped back a level
/// (hardware walk 2026-12-16: `view.disappear`, never `view.dismiss`).
///
/// This recognizer sits on the host's view and asks every other recognizer
/// that takes Menu to wait for it to fail. It never fails while it may
/// begin, so the presentation's dismissal only happens through the state
/// machine's `.exit` effect. It stands aside (and the others run as
/// before) while a station owns Menu (`StationControlsHost`).
final class MPVMenuPressRouter: NSObject, UIGestureRecognizerDelegate {
    let recognizer = UITapGestureRecognizer()
    /// Whether the router takes this Menu press; false hands it on.
    var isActive: () -> Bool = { true }
    private let onMenu: () -> Void

    init(onMenu: @escaping () -> Void) {
        self.onMenu = onMenu
        super.init()
        recognizer.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        recognizer.addTarget(self, action: #selector(menuPressed))
        recognizer.delegate = self
    }

    /// The recognizer's action: one Menu press.
    @objc func menuPressed() {
        onMenu()
    }

    /// Whether `other` acts on the Menu button.
    static func takesMenu(_ other: UIGestureRecognizer) -> Bool {
        other.allowedPressTypes.contains(NSNumber(value: UIPress.PressType.menu.rawValue))
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        isActive()
    }

    /// Every other Menu recognizer (the presentation's, SwiftUI's) waits
    /// for this one to fail.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
        other !== recognizer && Self.takesMenu(other)
    }
}
