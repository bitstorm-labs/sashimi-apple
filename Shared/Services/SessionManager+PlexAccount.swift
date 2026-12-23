import Foundation

/// A saved Plex server belongs to the account it was added with (#1151): the
/// same server through another account is another entry.
extension SessionManager {
    /// Whether `account` is the one `server` was saved with. When either isn't
    /// known: yes.
    static func isAccount(_ account: PlexAccount?, of server: ServerConfig) -> Bool {
        guard let known = server.plex?.accountUUID, !known.isEmpty,
              let uuid = account?.uuid, !uuid.isEmpty else { return true }
        return known == uuid
    }

    /// Signing in again for `server` was done with another account: `choice`,
    /// the same server through that account, is added as its own entry, or
    /// signed in again if it is one already, and made active. `server` stays
    /// signed out, with its waiting reports. False when nothing answered or
    /// the token couldn't be saved.
    func signInToPlexServer(
        _ choice: PlexServerChoice, as account: PlexAccount, insteadOf server: ServerConfig
    ) async throws -> Bool {
        let saved = servers.first {
            $0.kind == .plex && $0.plex?.machineIdentifier == choice.id && $0.plex?.accountUUID == account.uuid
        }
        if let saved {
            guard await reauthorizePlexServer(id: saved.id, from: [choice]) else { throw SessionError.credentialStorageFailed }
        } else {
            guard try await addPlexServers([choice], account: account) > 0 else { return false }
            plexServerAddedSeparately = choice.name
        }
        // Only now, as in `reauthorizePlexServer`.
        if reauthServer?.id == server.id { reauthServer = nil }
        return true
    }
}
