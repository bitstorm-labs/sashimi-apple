import Foundation

/// The `sashimi://` link waiting for the app to be able to open it. A link
/// that arrives before the session is restored, or while the Wrapped story
/// covers the screen, is kept here and replayed once that is over. A newer
/// link replaces an older one: the last link wins.
struct DeepLinkInbox: Equatable {
    enum Disposition: Equatable {
        case resolve(DeepLink)
        case stashed
    }

    private(set) var pending: DeepLink?

    /// `closeStoryForNavigation` runs only for a signed-in user, and returns
    /// true when it closed an open story: the link then waits for the story's
    /// dismissal instead of presenting under it.
    mutating func receive(
        _ link: DeepLink,
        isAuthenticated: Bool,
        closeStoryForNavigation: () -> Bool
    ) -> Disposition {
        guard isAuthenticated, !closeStoryForNavigation() else {
            pending = link
            return .stashed
        }
        pending = nil
        return .resolve(link)
    }

    /// The stashed link, once the user is signed in.
    mutating func replay(isAuthenticated: Bool) -> DeepLink? {
        guard isAuthenticated, let link = pending else { return nil }
        pending = nil
        return link
    }

    /// Signed out: a link meant for the last account must not open under the next.
    mutating func discard() {
        pending = nil
    }
}
