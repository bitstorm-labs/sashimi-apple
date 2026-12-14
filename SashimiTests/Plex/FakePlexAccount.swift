import Foundation
@testable import Sashimi

/// A shared Plex account held in memory: no plex.tv calls, no Keychain.
/// Signed out unless built with a token.
final class FakePlexAccount: PlexAccountProviding {
    private var storedAccount: PlexAccount?
    private var storedToken: String?
    /// What `adopt` answers; `.signedIn` keeps the token.
    var adoptResult: PlexAccountCheck = .signedIn
    /// What `revalidate` answers; `.rejected` signs out.
    var revalidateResult: PlexAccountCheck = .signedIn
    /// What `servers` answers. `PlexError.unauthorized` signs out first, like the store.
    var serversResult: Result<[PlexServerChoice], Error> = .success([])
    private(set) var serverLookups = 0
    private(set) var adoptedTokens: [String] = []
    /// Runs inside `adopt`, before it answers (a cancel while plex.tv checks).
    var onAdopt: (@MainActor () -> Void)?
    private(set) var revalidations = 0

    init(token: String? = nil, username: String = "owner") {
        storedToken = token
        storedAccount = token == nil ? nil : PlexAccount(uuid: "account-uuid", username: username, thumb: nil)
    }

    @MainActor var account: PlexAccount? { storedAccount }

    @MainActor func token() -> String? { storedAccount == nil ? nil : storedToken }

    @MainActor func adopt(token: String) async -> PlexAccountCheck {
        adoptedTokens.append(token)
        onAdopt?()
        if adoptResult == .signedIn {
            storedToken = token
            storedAccount = PlexAccount(uuid: "account-uuid", username: "owner", thumb: nil)
        }
        return adoptResult
    }

    @MainActor func revalidate() async -> PlexAccountCheck {
        revalidations += 1
        if revalidateResult == .rejected {
            storedToken = nil
            storedAccount = nil
        }
        return revalidateResult
    }

    @MainActor func signOutLocally() {
        storedToken = nil
        storedAccount = nil
    }

    @MainActor func servers() async throws -> [PlexServerChoice] {
        serverLookups += 1
        if case .failure(PlexError.unauthorized) = serversResult {
            storedToken = nil
            storedAccount = nil
        }
        return try serversResult.get()
    }
}

extension PlexAccountStore {
    /// A store signed in as `owner` with `token`, kept in memory and a
    /// throwaway defaults suite.
    @MainActor
    static func testStore(token: String?, username: String = "owner") -> PlexAccountStore {
        let defaults = UserDefaults(suiteName: "PlexAccountStore.test.\(UUID().uuidString)") ?? .standard
        if token != nil, let data = try? JSONEncoder().encode(PlexAccount(uuid: "account-uuid", username: username, thumb: nil)) {
            defaults.set(data, forKey: PlexAccountStore.accountKey)
        }
        return PlexAccountStore(defaults: defaults, keychain: InMemoryPlexTokenStore(token))
    }
}
