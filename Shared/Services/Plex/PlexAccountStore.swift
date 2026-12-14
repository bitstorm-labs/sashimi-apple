import Foundation

/// Where the one Plex account token lives: the Keychain in the app, memory in tests.
protocol PlexTokenStore: AnyObject {
    func get() -> String?
    func set(_ token: String?)
}

final class KeychainPlexTokenStore: PlexTokenStore {
    private static let key = "plex.accountToken"

    func get() -> String? { KeychainHelper.get(forKey: Self.key) }

    func set(_ token: String?) {
        if let token {
            _ = KeychainHelper.save(token, forKey: Self.key)
        } else {
            _ = KeychainHelper.delete(forKey: Self.key)
        }
    }
}

protocol PlexAccountProviding: AnyObject {
    @MainActor var account: PlexAccount? { get }
    @MainActor func token() -> String?
    /// Verifies the token against plex.tv, then keeps it. False (nothing saved) when plex.tv refuses it.
    @MainActor func adopt(token: String) async -> Bool
}

/// The one Plex account token, shared by Plex servers, the Watchlist's
/// Connect Plex and Seerr's Plex login.
@MainActor
final class PlexAccountStore: ObservableObject, PlexAccountProviding {
    static let shared = PlexAccountStore()
    private static let accountKey = "plex.account"

    @Published private(set) var account: PlexAccount?
    private let defaults: UserDefaults
    private let keychain: PlexTokenStore

    init(defaults: UserDefaults = .standard, keychain: PlexTokenStore = KeychainPlexTokenStore()) {
        self.defaults = defaults
        self.keychain = keychain
        if keychain.get() != nil,
           let data = defaults.data(forKey: Self.accountKey),
           let saved = try? JSONDecoder().decode(PlexAccount.self, from: data) {
            account = saved
        }
    }

    func token() -> String? { keychain.get() }

    func adopt(token: String) async -> Bool {
        guard !token.isEmpty,
              let verified = try? await PlexTVClient(accountToken: token, defaults: defaults).user() else { return false }
        keychain.set(token)
        if let data = try? JSONEncoder().encode(verified) { defaults.set(data, forKey: Self.accountKey) }
        account = verified
        return true
    }

    /// Forgets the token and account on this device. Task 16 adds the
    /// fan-out to Seerr and the Watchlist.
    func signOutLocally() {
        keychain.set(nil)
        defaults.removeObject(forKey: Self.accountKey)
        account = nil
    }
}
