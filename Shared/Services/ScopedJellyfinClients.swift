import Foundation
import os

/// One scoped `JellyfinClient` per saved server (#999).
///
/// Every client owns up to four URLSessions, and a URLSession keeps itself
/// and its delegate alive until it is invalidated. Per-server clients used
/// to be built per search, filmography, discovery, App Intent, download and
/// queued playback report, and none was ever invalidated, so a long offline
/// stretch left hundreds behind. Callers now share one client per server id,
/// rebuilt only when the server's address, token, user or device id changes, and
/// closed when it is replaced or dropped (`remove`). A caller whose token is
/// no longer the server's gets the client that has the saved one (#1180).
///
/// A scoped client refuses `configure`/`clearCredentials`, so sharing it can
/// never send one caller's requests to another server.
///
/// `SessionManager.makeClient(for:)` is the usual way in; code off the main
/// actor that already holds the server and its token (multi-server search,
/// App Intents) calls `client(...)` directly.
enum ScopedJellyfinClients {
    private struct Key: Equatable {
        let url: URL
        let token: String
        let userId: String
        let deviceId: String
        /// Tests' stub protocols are read when a client is made, so a client
        /// made under other stubs is not the one a test asked for.
        let protocolClasses: [ObjectIdentifier]
    }

    private struct Entry {
        let key: Key
        let client: JellyfinClient
    }

    private static let entries = OSAllocatedUnfairLock<[String: Entry]>(initialState: [:])

    /// The shared client for `serverID` at this address and credential.
    /// The lock only guards the dictionary: making a client creates
    /// URLSessions, and closing one is an actor call, so both happen outside.
    static func client(serverID: String, url: URL, token: String, userId: String, deviceId: String) -> JellyfinClient {
        let key = Key(url: url, token: token, userId: userId, deviceId: deviceId,
                      protocolClasses: JellyfinClient.testURLProtocolClasses.map { ObjectIdentifier($0) })
        if let hit = entries.withLock({ $0[serverID] }), hit.key == key || isEarlier(token, than: hit.key, serverID: serverID) {
            return hit.client
        }

        let made = JellyfinClient.pinned(serverURL: url, accessToken: token, userId: userId, deviceId: deviceId)
        let (winner, replaced) = entries.withLock { cache -> (JellyfinClient, JellyfinClient?) in
            // Another caller may have made one meanwhile; theirs wins.
            if let current = cache[serverID], current.key == key { return (current.client, nil) }
            let old = cache[serverID]?.client
            cache[serverID] = Entry(key: key, client: made)
            return (made, old)
        }
        if winner !== made { Task { await made.close() } }
        if let replaced { Task { await replaced.close() } }
        return winner
    }

    /// Read before a new sign-in replaced it, say by a Spotlight refresh that
    /// was under way: `current` has the saved token, and this isn't it.
    private static func isEarlier(_ token: String, than current: Key, serverID: String) -> Bool {
        token != current.token && !ServerToken.mayHold(token, serverID: serverID)
            && ServerToken.mayHold(current.token, serverID: serverID)
    }

    /// Takes `serverID`'s client out of the cache without closing it, for a
    /// caller that still has one last request to send (`revokeSession`) and
    /// closes it afterwards.
    @discardableResult
    static func take(serverID: String) -> JellyfinClient? {
        entries.withLock { $0.removeValue(forKey: serverID)?.client }
    }

    /// Drops and closes `serverID`'s client: the server was removed, signed
    /// out, or its token is gone. Requests already running still finish.
    static func remove(serverID: String) {
        guard let client = take(serverID: serverID) else { return }
        Task { await client.close() }
    }

    /// The cached client for `serverID`, if any (tests).
    static func cached(serverID: String) -> JellyfinClient? {
        entries.withLock { $0[serverID]?.client }
    }
}
