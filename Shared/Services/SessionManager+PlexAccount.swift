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

    /// The entry `account` already has for the same server as `server`.
    func savedPlexServer(sameAs server: ServerConfig, of account: PlexAccount) -> ServerConfig? {
        servers.first {
            $0.isSameServer(as: server) && $0.kind == .plex && $0.plex?.accountUUID == account.uuid
        }
    }

    /// Signing in again for `server` was done with another account: `choice`,
    /// the same server through that account, is added as its own entry and
    /// made active. `server` stays signed out, with its waiting reports.
    /// False when nothing answered.
    func addPlexServer(
        _ choice: PlexServerChoice, of account: PlexAccount, insteadOf server: ServerConfig
    ) async throws -> Bool {
        guard try await addPlexServers([choice], account: account) > 0 else { return false }
        plexServerAddedSeparately = choice.name
        // Only now, as in `reauthorizePlexServer`.
        if reauthServer?.id == server.id { reauthServer = nil }
        return true
    }
}

extension SessionManager {
    /// The signed-in account's name; nil also when it has none, so a label
    /// falls back to its own word.
    var currentUserName: String? {
        currentUser.map { AccountName.shown($0.name) }.flatMap { $0.isEmpty ? nil : $0 }
    }
}

extension ServerConfig {
    /// One server, whoever is signed in to it.
    func isSameServer(as other: ServerConfig) -> Bool {
        guard kind == other.kind else { return false }
        guard kind == .plex else { return url == other.url }
        return plex != nil && plex?.machineIdentifier == other.plex?.machineIdentifier
    }
}
