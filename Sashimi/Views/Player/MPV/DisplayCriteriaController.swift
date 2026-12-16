import AVFoundation
import AVKit
import UIKit

/// Asks the TV (through the window's `AVDisplayManager`) for the mode mpv's
/// title wants, and lets it go. Only when the viewer turned on Match Content
/// (`isDisplayCriteriaMatchingEnabled`); otherwise the TV stays as it is.
@MainActor
final class DisplayCriteriaController: DisplayCriteriaApplying {
    private let window: () -> UIWindow?
    /// The manager this controller set criteria on, so `clear` lets go of
    /// its own request only and never one AVPlayer's screen made.
    private weak var appliedManager: AVDisplayManager?

    init(window: @escaping () -> UIWindow?) {
        self.window = window
    }

    func apply(_ plan: DisplayCriteriaPlan?) {
        guard let manager = window()?.avDisplayManager, manager.isDisplayCriteriaMatchingEnabled else { return }
        guard let plan, let format = plan.formatDescription() else {
            clear()
            return
        }
        manager.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: plan.refreshRate, formatDescription: format)
        appliedManager = manager
    }

    /// Idempotent: a second call finds nothing of its own to clear.
    func clear() {
        appliedManager?.preferredDisplayCriteria = nil
        appliedManager = nil
    }

    /// The app's key window, for a host whose view isn't in one yet.
    static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }
}

extension MPVPlayerViewController {
    /// mpv doesn't ask the TV for the title's range and rate; the view model
    /// does, through this. Set once per view model (an injected recorder
    /// stays); the load already under way is applied on arrival.
    func installDisplayCriteria() {
        guard viewModel.displayCriteria == nil else { return }
        viewModel.displayCriteria = DisplayCriteriaController { [weak self] in
            self?.viewIfLoaded?.window ?? DisplayCriteriaController.keyWindow()
        }
    }
}
