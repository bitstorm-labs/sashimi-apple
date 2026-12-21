import SwiftUI
import UIKit

extension View {
    /// A two-button confirmation for something that cannot be undone, which
    /// always opens with Cancel focused.
    ///
    /// SwiftUI's `alert` and `confirmationDialog` give no say over which
    /// button the remote lands on: `keyboardShortcut(.defaultAction)` is
    /// unavailable on tvOS, and focus simply goes wherever that tvOS release
    /// lays the buttons out. `UIAlertController.preferredAction` is the one
    /// thing the system honours, so the alert is presented through UIKit.
    /// Menu dismisses it as Cancel.
    ///
    /// - Parameter onConfirm: runs while `isPresented` is still true, so it
    ///   can read whatever state the binding is derived from.
    func destructiveConfirmation(
        _ title: String,
        isPresented: Binding<Bool>,
        message: String,
        confirmTitle: String,
        onConfirm: @escaping () -> Void
    ) -> some View {
        background(
            DestructiveConfirmationPresenter(
                title: title,
                message: message,
                confirmTitle: confirmTitle,
                isPresented: isPresented,
                onConfirm: onConfirm
            )
            .accessibilityHidden(true)
        )
    }
}

struct DestructiveConfirmationPresenter: UIViewControllerRepresentable {
    let title: String
    let message: String
    let confirmTitle: String
    @Binding var isPresented: Bool
    let onConfirm: () -> Void

    final class Coordinator {
        weak var alert: UIAlertController?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        let anchor = UIViewController()
        anchor.view.isUserInteractionEnabled = false
        return anchor
    }

    func updateUIViewController(_ anchor: UIViewController, context: Context) {
        let coordinator = context.coordinator
        if isPresented, coordinator.alert == nil {
            let alert = makeAlert(coordinator: coordinator)
            coordinator.alert = alert
            // Deferred a turn: the anchor may not be in a window yet during
            // the update that flips the binding.
            DispatchQueue.main.async {
                Self.present(alert, on: anchor, coordinator: coordinator, retries: Self.presentRetries) {
                    isPresented = false
                }
            }
        } else if !isPresented, let alert = coordinator.alert {
            coordinator.alert = nil
            alert.dismiss(animated: true)
        }
    }

    /// Main-queue turns the presenter waits for a window, or for a dialog
    /// still on screen to start leaving, before it gives the binding back.
    static let presentRetries = 3

    /// Shows the alert, or gives the binding back when it can't be shown:
    /// otherwise the flag stays true and the sheet never opens again. With
    /// `retries` left, a missing window gets another main-queue turn first, so
    /// a slow first layout does not make the action do nothing. So does a
    /// presentation UIKit refuses (another controller is up and not leaving,
    /// such as the dialog this alert follows before its dismissal starts).
    /// One being dismissed is fine: UIKit shows the alert once it has gone.
    /// An alert that was replaced meanwhile is dropped quietly: its successor
    /// owns the flag.
    static func present(
        _ alert: UIAlertController,
        on anchor: UIViewController,
        coordinator: Coordinator,
        retries: Int = 0,
        handBack: @escaping () -> Void
    ) {
        guard coordinator.alert === alert, alert.presentingViewController == nil else { return }
        if anchor.viewIfLoaded?.window != nil, !presentationInTheWay(of: anchor) {
            anchor.present(alert, animated: true)
            // Refused after all (UIKit only logs it): treat it like no window.
            guard alert.presentingViewController == nil, !dismissalInFlight(over: anchor) else { return }
            retryOrHandBack(alert, on: anchor, coordinator: coordinator, retries: retries, handBack: handBack)
        } else {
            retryOrHandBack(alert, on: anchor, coordinator: coordinator, retries: retries, handBack: handBack)
        }
    }

    private static func retryOrHandBack(
        _ alert: UIAlertController,
        on anchor: UIViewController,
        coordinator: Coordinator,
        retries: Int,
        handBack: @escaping () -> Void
    ) {
        if retries > 0 {
            DispatchQueue.main.async {
                present(alert, on: anchor, coordinator: coordinator, retries: retries - 1, handBack: handBack)
            }
        } else {
            coordinator.alert = nil
            handBack()
        }
    }

    /// The root of `anchor`'s presentation context, which UIKit presents from.
    private static func presentationContext(of anchor: UIViewController) -> UIViewController {
        var context = anchor
        while let parent = context.parent { context = parent }
        return context
    }

    /// Another controller is up and not on its way out: UIKit would refuse.
    private static func presentationInTheWay(of anchor: UIViewController) -> Bool {
        guard let presented = presentationContext(of: anchor).presentedViewController else { return false }
        return !presented.isBeingDismissed
    }

    private static func dismissalInFlight(over anchor: UIViewController) -> Bool {
        presentationContext(of: anchor).presentedViewController?.isBeingDismissed ?? false
    }

    static func dismantleUIViewController(_ anchor: UIViewController, coordinator: Coordinator) {
        coordinator.alert?.dismiss(animated: false)
        coordinator.alert = nil
    }

    private func makeAlert(coordinator: Coordinator) -> UIAlertController {
        DestructiveConfirmationAlert.make(
            title: title,
            message: message,
            confirmTitle: confirmTitle,
            onConfirm: {
                coordinator.alert = nil
                onConfirm()
                isPresented = false
            },
            onCancel: {
                coordinator.alert = nil
                isPresented = false
            }
        )
    }
}

enum DestructiveConfirmationAlert {
    static func make(
        title: String,
        message: String,
        confirmTitle: String,
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> UIAlertController {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        let confirm = UIAlertAction(title: confirmTitle, style: .destructive) { _ in onConfirm() }
        let cancel = UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in onCancel() }
        alert.addAction(confirm)
        alert.addAction(cancel)
        // What decides where the remote starts: without it focus follows
        // the system's button layout, which is not ours to rely on.
        alert.preferredAction = cancel
        return alert
    }
}
