import Foundation

extension SessionManager {
    /// The signed-in person's picture for the sidebar: the Jellyfin user
    /// image, or on a Plex server the Plex account's own avatar (Plex has no
    /// per-server user image).
    var avatarURL: URL? {
        if activeServer?.kind == .plex { return plexAccountStore.account?.thumb }
        return currentUser.flatMap { JellyfinClient.shared.userImageURL(userId: $0.id) }
    }
}
