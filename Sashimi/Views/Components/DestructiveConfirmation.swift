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
                Self.present(alert, on: anchor, coordinator: coordinator, retries: 1) { isPresented = false }
            }
        } else if !isPresented, let alert = coordinator.alert {
            coordinator.alert = nil
            alert.dismiss(animated: true)
        }
    }

    /// Shows the alert, or gives the binding back when it can't be shown:
    /// otherwise the flag stays true and the sheet never opens again. With
    /// `retries` left, a missing window gets another main-queue turn first, so
    /// a slow first layout does not make the action do nothing. An alert that
    /// was replaced meanwhile is dropped quietly: its successor owns the flag.
    static func present(
        _ alert: UIAlertController,
        on anchor: UIViewController,
        coordinator: Coordinator,
        retries: Int = 0,
        handBack: @escaping () -> Void
    ) {
        guard coordinator.alert === alert else { return }
        if anchor.viewIfLoaded?.window != nil {
            anchor.present(alert, animated: true)
        } else if retries > 0 {
            DispatchQueue.main.async {
                present(alert, on: anchor, coordinator: coordinator, retries: retries - 1, handBack: handBack)
            }
        } else {
            coordinator.alert = nil
            handBack()
        }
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
