import Foundation

/// Where the one Plex account token lives: the Keychain in the app, memory in tests.
protocol PlexTokenStore: AnyObject {
    func get() -> String?
    /// Like `get`, but says when the store couldn't answer at all.
    func lookup() -> KeychainHelper.Lookup
    /// False when the store refused the write.
    @discardableResult func set(_ token: String?) -> Bool
}

final class KeychainPlexTokenStore: PlexTokenStore {
    private static let key = "plex.accountToken"

    func get() -> String? { KeychainHelper.get(forKey: Self.key) }

    func lookup() -> KeychainHelper.Lookup { KeychainHelper.lookup(forKey: Self.key) }

    @discardableResult func set(_ token: String?) -> Bool {
        if let token { return KeychainHelper.save(token, forKey: Self.key) }
        return KeychainHelper.delete(forKey: Self.key)
    }
}

extension PlexTokenStore {
    /// Stores that always answer (memory) never report `.unavailable`.
    func lookup() -> KeychainHelper.Lookup { get().map { .found($0) } ?? .notFound }
}

/// What plex.tv said about a token, so a sign-in screen can tell "no
/// network" from "sign-in rejected".
enum PlexAccountCheck: Equatable, Sendable {
    /// plex.tv accepted it; the token and account are saved.
    case signedIn
    /// plex.tv refused it (401). Nothing is saved; a checked saved token is
    /// signed out locally.
    case rejected
    /// plex.tv couldn't be reached or answered oddly. Nothing changed.
    case unreachable
    /// plex.tv accepted it but the Keychain refused it. Nothing is saved.
    case notSaved
    /// The person cancelled while plex.tv answered. Nothing changed.
    case cancelled
}

protocol PlexAccountProviding: AnyObject {
    @MainActor var account: PlexAccount? { get }
    /// The shared token, only while an account goes with it.
    @MainActor func token() -> String?
    /// Verifies the token against plex.tv, then keeps it in place of the
    /// account there was. Nothing changes unless plex.tv accepts it and
    /// `isWanted` still holds by then.
    @MainActor func adopt(token: String, isWanted: @MainActor () -> Bool) async -> PlexAccountCheck
    /// Asks plex.tv whether the saved token still works. A 401 signs out
    /// locally; no answer changes nothing.
    @MainActor func revalidate() async -> PlexAccountCheck
    /// The servers the account reaches. A 401 signs out locally and rethrows.
    @MainActor func servers() async throws -> [PlexServerChoice]
    /// Forgets the token and account on this device only.
    @MainActor func signOutLocally()
}

extension PlexAccountProviding {
    @MainActor func adopt(token: String) async -> PlexAccountCheck { await adopt(token: token, isWanted: { true }) }
}

/// What "Sign out of Plex" would remove, for the confirmation to list.
struct SignOutImpact: Equatable {
    let plexServerNames: [String]
    let unlinksWatchlist: Bool
    let signsOutOfRequests: Bool
}

/// The one Plex account token, shared by Plex servers, the Watchlist's
/// Connect Plex and Seerr's Plex login.
@MainActor
final class PlexAccountStore: ObservableObject, PlexAccountProviding {
    static let shared = PlexAccountStore()

    /// The shared account: every app has the Plex account row and its sign-out.
    static let sharedSignIn: PlexAccountStore? = .shared
    static let accountKey = "plex.account"

    @Published private(set) var account: PlexAccount?
    private let defaults: UserDefaults
    private let keychain: PlexTokenStore

    /// A token without a readable account (or an account without a token) is
    /// a half-finished sign-in: it counts as signed out and the leftover
    /// token is removed, so "Signed in as" never disagrees with `token()`.
    /// A Keychain that can't answer (locked after a reboot, an extension
    /// launched early) is not "no token": the account is kept and nothing
    /// is deleted, or one bad read signs the person out of Plex for good.
    init(defaults: UserDefaults = .standard, keychain: PlexTokenStore = KeychainPlexTokenStore()) {
        self.defaults = defaults
        self.keychain = keychain
        let saved = defaults.data(forKey: Self.accountKey).flatMap { try? JSONDecoder().decode(PlexAccount.self, from: $0) }
        switch keychain.lookup() {
        case .found:
            if let saved {
                account = saved
            } else {
                keychain.set(nil)
                defaults.removeObject(forKey: Self.accountKey)
            }
        case .notFound:
            defaults.removeObject(forKey: Self.accountKey)
        case .unavailable:
            account = saved
        }
    }

    func token() -> String? {
        guard account != nil else { return nil }
        return keychain.get()
    }

    func adopt(token: String, isWanted: @MainActor () -> Bool) async -> PlexAccountCheck {
        guard !token.isEmpty else { return .rejected }
        let verified: PlexAccount
        do {
            verified = try await PlexTVClient(accountToken: token, defaults: defaults).user()
        } catch PlexError.unauthorized {
            return .rejected
        } catch {
            return .unreachable
        }
        guard isWanted() else { return .cancelled }
        return save(token: token, account: verified) ? .signedIn : .notSaved
    }

    func revalidate() async -> PlexAccountCheck {
        guard let token = token() else { return .rejected }
        do {
            let verified = try await PlexTVClient(accountToken: token, defaults: defaults).user()
            // Signed out while plex.tv answered: don't bring it back.
            guard self.token() == token else { return .rejected }
            // The token is already saved; a failed refresh keeps the old account.
            _ = save(token: token, account: verified)
            return .signedIn
        } catch PlexError.unauthorized {
            if self.token() == token { signOutLocally() }
            return .rejected
        } catch {
            return .unreachable
        }
    }

    /// The servers this account reaches. A 401 means the account token itself
    /// was revoked: the account is signed out on this device (saved Plex
    /// servers are kept, for re-sign-in) and the error is rethrown.
    func servers() async throws -> [PlexServerChoice] {
        guard let token = token() else { throw PlexError.notSignedIn }
        do {
            return try await PlexTVClient(accountToken: token, defaults: defaults).servers()
        } catch PlexError.unauthorized {
            if self.token() == token { signOutLocally() }
            throw PlexError.unauthorized
        }
    }

    /// Forgets the token and account on this device only. Saved Plex servers,
    /// the Watchlist link and a Seerr session are left alone.
    func signOutLocally() {
        keychain.set(nil)
        defaults.removeObject(forKey: Self.accountKey)
        account = nil
    }

    func impact(servers: [ServerConfig], watchlistLinked: Bool, seerrSignedInWithPlex: Bool) -> SignOutImpact {
        SignOutImpact(
            plexServerNames: servers.filter { $0.kind == .plex }.map(\.displayName),
            unlinksWatchlist: watchlistLinked,
            signsOutOfRequests: seerrSignedInWithPlex
        )
    }

    /// "Sign out of Plex": removes every Plex server, the Watchlist's Plex
    /// link (while the active Jellyfin server's Watchlist is linked) and a
    /// Seerr session that came from Plex, then the token and account.
    /// Jellyfin servers are never touched.
    ///
    /// False when the Watchlist couldn't be unlinked: then nothing else is
    /// removed and the account stays signed in, so the confirmation's
    /// promise never half-happens and the person can try again.
    @discardableResult
    func signOutEverywhere(session: SessionManager, watchlist: WatchlistStore, seerr: SeerrSession) async -> Bool {
        // The Watchlist first, while a Jellyfin server may still be active.
        if Self.isWatchlistLinked(watchlist) {
            guard await watchlist.unlink() else { return false }
        }
        if seerr.signedInWithPlex {
            await seerr.signOut()
        }
        // The active Plex server last, so removing it hands over to a
        // Jellyfin server (or signs out), never to another Plex server that
        // is about to go too.
        let plexIDs = session.servers.filter { $0.kind == .plex }.map(\.id)
        let activeID = session.activeServerId
        for id in plexIDs where id != activeID {
            await session.removeServer(id: id)
        }
        if let activeID, plexIDs.contains(activeID) {
            await session.removeServer(id: activeID)
        }
        signOutLocally()
        return true
    }

    /// The Watchlist counts as linked only while its plugin answers for the
    /// active server and holds a Plex link.
    static func isWatchlistLinked(_ watchlist: WatchlistStore) -> Bool {
        watchlist.isAvailable && watchlist.watchlist?.plex != nil
    }

    /// False (nothing changed) when the account can't be encoded or the
    /// Keychain refuses the token.
    private func save(token: String, account verified: PlexAccount) -> Bool {
        guard let data = try? JSONEncoder().encode(verified), keychain.set(token) else { return false }
        defaults.set(data, forKey: Self.accountKey)
        account = verified
        return true
    }
}
