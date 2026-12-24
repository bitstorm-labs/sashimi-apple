import Foundation

extension SessionManager {
    /// The signed-in person's picture for the sidebar: the Jellyfin user
    /// image, or on a Plex server the Plex account's own avatar (Plex has no
    /// per-server user image). None while another account than the server's
    /// is signed in to Plex.
    var avatarURL: URL? {
        if let activeServer, activeServer.kind == .plex {
            let account = plexAccountStore.account
            return Self.isAccount(account, of: activeServer) ? account?.thumb : nil
        }
        return currentUser.flatMap { JellyfinClient.shared.userImageURL(userId: $0.id) }
    }
}
