import AVFoundation
import AVKit
import UIKit

/// Asks the TV (through the window's `AVDisplayManager`) for the mode mpv's
/// title wants, and lets it go. Only when the viewer turned on Match Content
/// (`isDisplayCriteriaMatchingEnabled`); otherwise the TV stays as it is.
@MainActor
final class DisplayCriteriaController: DisplayCriteriaApplying {
    private let window: () -> UIWindow?
    /// The manager this controller last set criteria on; nil once cleared.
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

    /// Nils the criteria this controller set. Idempotent: a second call
    /// finds nothing to clear.
    ///
    /// This does not detect criteria AVPlayerViewController set (it writes to
    /// the same manager). That they are never wiped comes from ordering in the
    /// view model: on a fallback, `settleDeferredDisplayCriteria` clears in
    /// `setupPlayer` before the AVPlayer is built, after which
    /// `displayCriteriaRequested` is false, so no later `retireEngine` on the
    /// AVPlayer path calls this again.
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
