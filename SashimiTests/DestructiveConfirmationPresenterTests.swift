import SwiftUI
import UIKit
import XCTest
@testable import Sashimi

/// `destructiveConfirmation` presents through UIKit. The alert factory is in
/// `DestructiveConfirmationTests`; these drive the presenter: it shows the
/// alert over a window, and gives the binding back when there is no window
/// to show it in (otherwise the flag stays true and the sheet never opens
/// again).
@MainActor
final class DestructiveConfirmationPresenterTests: XCTestCase {
    private final class Flag {
        var value: Bool
        init(_ value: Bool) { self.value = value }
    }

    private func makeHost(_ flag: Flag) -> UIHostingController<some View> {
        let binding = Binding(get: { flag.value }, set: { flag.value = $0 })
        return UIHostingController(rootView: Color.clear.destructiveConfirmation(
            "Delete?", isPresented: binding, message: "Gone for good.", confirmTitle: "Delete", onConfirm: {}
        ))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testWithNoWindowTheFlagIsHandedBack() {
        let coordinator = DestructiveConfirmationPresenter.Coordinator()
        let alert = DestructiveConfirmationAlert.make(
            title: "Delete?", message: "", confirmTitle: "Delete", onConfirm: {}, onCancel: {}
        )
        coordinator.alert = alert
        let anchor = UIViewController()
        anchor.loadViewIfNeeded()
        var handedBack = false

        DestructiveConfirmationPresenter.present(alert, on: anchor, coordinator: coordinator) { handedBack = true }

        XCTAssertTrue(handedBack, "the binding stayed true with nothing presented")
        XCTAssertNil(anchor.presentedViewController)
        XCTAssertNil(coordinator.alert)
    }

    func testOverAWindowTheAlertOpensOnCancel() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let flag = Flag(true)
        let host = makeHost(flag)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        try await waitUntil { host.presentedViewController is UIAlertController }

        let alert = try XCTUnwrap(host.presentedViewController as? UIAlertController)
        XCTAssertEqual(alert.preferredAction?.style, .cancel)
        XCTAssertTrue(flag.value)
    }

    /// A destructive choice made in a confirmation dialog asks for its alert
    /// while that dialog is still animating away. UIKit holds the new
    /// presentation until the dismissal has finished, which is what lets the
    /// Requests list drop its fixed 0.4 s delay (#1061).
    func testAnAlertAskedForDuringADialogsDismissalOpensAfterIt() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let flag = ObservedFlag()
        let host = UIHostingController(rootView: ObservedFlagView(flag: flag))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        try await waitUntil { host.viewIfLoaded?.window != nil }
        let dialog = UIAlertController(title: "Request", message: nil, preferredStyle: .alert)
        dialog.addAction(UIAlertAction(title: "Close", style: .cancel))
        await withCheckedContinuation { done in host.present(dialog, animated: false) { done.resume() } }
        XCTAssertTrue(host.presentedViewController === dialog)

        host.dismiss(animated: true)
        XCTAssertTrue(dialog.isBeingDismissed)
        flag.value = true

        try await waitUntil {
            (host.presentedViewController as? UIAlertController).map { $0 !== dialog } ?? false
        }

        let alert = try XCTUnwrap(host.presentedViewController as? UIAlertController)
        XCTAssertFalse(alert === dialog, "the alert was dropped while the dialog was still leaving")
        XCTAssertFalse(dialog.isBeingDismissed)
        XCTAssertEqual(alert.title, "Delete?")
        XCTAssertTrue(flag.value)
    }

    /// The alert can be asked for before the dialog it follows has started to
    /// leave. UIKit refuses that presentation and only logs it, so the flag
    /// used to stay true with nothing on screen, and no later confirmation
    /// could open either. It now retries for a few main-queue turns and then
    /// gives the binding back.
    func testAPresentationRefusedByADialogStillUpHandsTheFlagBack() async throws {
        let setup = try await hostWithDialog()
        let host = setup.host, dialog = setup.dialog
        defer { setup.window.isHidden = true }
        let coordinator = DestructiveConfirmationPresenter.Coordinator()
        let alert = DestructiveConfirmationAlert.make(
            title: "Delete?", message: "", confirmTitle: "Delete", onConfirm: {}, onCancel: {}
        )
        coordinator.alert = alert
        var handedBack = false

        DestructiveConfirmationPresenter.present(alert, on: host, coordinator: coordinator, retries: 2) {
            handedBack = true
        }
        try await waitUntil { handedBack }

        XCTAssertTrue(handedBack, "the flag stayed true with no alert on screen")
        XCTAssertNil(coordinator.alert)
        XCTAssertTrue(host.presentedViewController === dialog)
    }

    /// The same, when the dialog starts leaving within the retries: the
    /// alert opens after it.
    func testAPresentationRefusedByADialogStillUpOpensOnceItLeaves() async throws {
        let setup = try await hostWithDialog()
        let host = setup.host, dialog = setup.dialog
        defer { setup.window.isHidden = true }
        let coordinator = DestructiveConfirmationPresenter.Coordinator()
        let alert = DestructiveConfirmationAlert.make(
            title: "Delete?", message: "", confirmTitle: "Delete", onConfirm: {}, onCancel: {}
        )
        coordinator.alert = alert
        var handedBack = false

        DestructiveConfirmationPresenter.present(alert, on: host, coordinator: coordinator, retries: 3) {
            handedBack = true
        }
        host.dismiss(animated: true)
        try await waitUntil { host.presentedViewController === alert }

        XCTAssertTrue(host.presentedViewController === alert)
        XCTAssertFalse(dialog.isBeingDismissed)
        XCTAssertFalse(handedBack)
    }

    private struct DialogHost {
        let window: UIWindow
        let host: UIViewController
        let dialog: UIAlertController
    }

    private func hostWithDialog() async throws -> DialogHost {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await waitUntil { host.viewIfLoaded?.window != nil }
        let dialog = UIAlertController(title: "Request", message: nil, preferredStyle: .alert)
        dialog.addAction(UIAlertAction(title: "Close", style: .cancel))
        await withCheckedContinuation { done in host.present(dialog, animated: false) { done.resume() } }
        return DialogHost(window: window, host: host, dialog: dialog)
    }
}

private final class ObservedFlag: ObservableObject {
    @Published var value = false
}

private struct ObservedFlagView: View {
    @ObservedObject var flag: ObservedFlag

    var body: some View {
        Color.clear.destructiveConfirmation(
            "Delete?", isPresented: $flag.value, message: "Gone for good.", confirmTitle: "Delete", onConfirm: {}
        )
    }
}
