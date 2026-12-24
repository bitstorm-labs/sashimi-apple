import Foundation

/// A saved server's token: the only place that reads or writes one (#1109).
///
/// A Jellyfin token's Keychain item also says which address and user it was
/// saved for, written in one go with it. The server list is stored apart from
/// the Keychain, and its last write can be lost when the app is closed. A token
/// that isn't for the entry's address and user counts as none: the entry asks
/// for a sign-in, and the token is neither sent nor deleted.
///
/// A token that doesn't say, from an earlier version, counts as the entry's
/// own. A Plex one never says: plex.tv gives those servers new addresses.
///
/// Nothing here is logged: it is an address, a user and a token.
enum ServerToken {
    enum Lookup: Equatable {
        case found(String)
        case notFound
        /// Saved for another address or user than the entry's.
        case forAnother
        /// The Keychain can't answer now. That says nothing about the token.
        case unavailable
    }

    static func lookup(for server: ServerConfig) -> Lookup {
        let (item, mark) = KeychainHelper.lookupWithMark(forKey: key(server.id))
        return answer(item, mark: mark, for: server)
    }

    static func answer(_ item: KeychainHelper.Lookup, mark: Data?, for server: ServerConfig) -> Lookup {
        switch item {
        case .found(let token):
            guard server.kind == .jellyfin, let mark else { return .found(token) }
            return Owner(mark: mark)?.isUser(server.userId, at: server.url) == true ? .found(token) : .forAnother
        case .notFound:
            return .notFound
        case .unavailable:
            return .unavailable
        }
    }

    static func get(for server: ServerConfig) -> String? {
        guard case .found(let token) = lookup(for: server) else { return nil }
        return token
    }

    /// For an id that isn't in the server list, so there is no entry to
    /// compare with: only for a request to the address it was saved for.
    static func get(unlistedID: String, for url: URL) -> String? {
        let (item, mark) = KeychainHelper.lookupWithMark(forKey: key(unlistedID))
        guard case .found(let token) = item else { return nil }
        guard let mark else { return token }
        return Owner(mark: mark)?.serves(url) == true ? token : nil
    }

    /// Whether the entry's item has this very token, whoever it is for, or
    /// the Keychain can't say.
    static func mayHold(_ token: String, serverID: String) -> Bool {
        switch KeychainHelper.lookup(forKey: key(serverID)) {
        case .found(let held): return held == token
        case .notFound: return false
        case .unavailable: return true
        }
    }

    /// `server` is the entry the token was issued for, as it is or is about to be saved.
    static func save(_ token: String, for server: ServerConfig) -> Bool {
        guard server.kind == .jellyfin else { return KeychainHelper.save(token, forKey: key(server.id)) }
        guard let mark = Owner(of: server).mark else { return false }
        return KeychainHelper.save(token, forKey: key(server.id), mark: mark)
    }

    @discardableResult
    static func delete(serverID: String) -> Bool {
        KeychainHelper.delete(forKey: key(serverID))
    }

    /// Tokens of servers that never got into the list. `listed` is a saved
    /// list that could be read. Only a token that says whom it is for: a Plex
    /// one or one from an earlier version doesn't, and stays. Call it where no
    /// sign-in can be between its saves.
    static func forgetAll(except listed: [ServerConfig]) {
        let kept = Set(listed.map { key($0.id) })
        for key in KeychainHelper.keys(withPrefix: keyPrefix) where !kept.contains(key) {
            guard let mark = KeychainHelper.lookupWithMark(forKey: key).mark, Owner(mark: mark) != nil else { continue }
            KeychainHelper.delete(forKey: key)
        }
    }

    private static let keyPrefix = "accessToken."
    private static func key(_ serverID: String) -> String { keyPrefix + serverID }

    /// Whether two addresses are one, however they are written: capitals in
    /// the scheme or host, the default port, a slash at the end, a sign-in in front.
    static func isSameAddress(_ lhs: URL, _ rhs: URL) -> Bool {
        isSameOrigin(lhs, rhs) && path(lhs) == path(rhs)
    }

    private static func isSameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased()
            && port(lhs) == port(rhs)
    }

    private static func port(_ url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    private static func path(_ url: URL) -> String {
        url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// Whom a token was saved for. Compared as it is read, so the rules for
    /// what counts as the same can change without a new sign-in.
    private struct Owner: Codable {
        let url: URL
        let user: String

        init(of server: ServerConfig) {
            var parts = URLComponents(url: server.url, resolvingAgainstBaseURL: false)
            parts?.user = nil
            parts?.password = nil
            url = parts?.url ?? server.url
            user = server.userId
        }

        init?(mark: Data) {
            guard let owner = try? JSONDecoder().decode(Self.self, from: mark) else { return nil }
            self = owner
        }

        var mark: Data? { try? JSONEncoder().encode(self) }

        func isUser(_ id: String, at address: URL) -> Bool {
            Self.plain(id) == Self.plain(user) && ServerToken.isSameAddress(url, address)
        }

        func serves(_ request: URL) -> Bool {
            let base = ServerToken.path(url), path = ServerToken.path(request)
            return ServerToken.isSameOrigin(url, request) && (base.isEmpty || path == base || path.hasPrefix(base + "/"))
        }

        /// Jellyfin writes the same id with and without dashes.
        private static func plain(_ id: String) -> String {
            id.replacingOccurrences(of: "-", with: "").lowercased()
        }
    }
}
