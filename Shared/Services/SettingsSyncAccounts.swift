import Foundation

/// One account on this device: a saved server entry and the user it is
/// signed in as (an edit can give the same entry another user).
struct SettingsSyncAccount: Equatable {
    let serverID: String
    let userID: String

    init(serverID: String, userID: String) {
        self.serverID = serverID
        self.userID = userID
    }

    init(_ server: ServerConfig) {
        self.init(serverID: server.id, userID: server.userId)
    }

    init?(key: String) {
        guard let separator = key.lastIndex(of: "|") else { return nil }
        self.init(serverID: String(key[..<separator]), userID: String(key[key.index(after: separator)...]))
    }

    var key: String { "\(serverID)|\(userID)" }
}

/// Whose settings the device is showing, and what every other account left
/// here. The app reads its settings from the same UserDefaults keys as ever;
/// those, and the sync bookkeeping beside them, are the current account's,
/// and are swapped when another account becomes the active one. So a change
/// can only ever carry the stamp of the account it was made under.
@MainActor
struct SettingsSyncAccounts {
    /// The account the live settings and stamps belong to.
    static let ownerKey = "settingsSyncOwner"
    /// Set while the live settings are being replaced. Found at launch, the
    /// app was killed half way: they are a mix, and nobody's to keep.
    static let enteringKey = "settingsSyncEntering"
    static let profilesKey = "settingsSyncAccounts"

    /// The sync bookkeeping that goes with the settings.
    private static let stateKeys = [SettingsSyncService.stampsKey, SettingsSyncService.snapshotKey, SettingsSyncService.layoutCacheKey]

    let defaults: UserDefaults

    /// Nil before the first account, and on an install from before settings
    /// were kept per account.
    var owner: String? { defaults.string(forKey: Self.ownerKey) }

    /// Whether the live settings are some account's, whole.
    var isSettled: Bool { owner != nil && defaults.string(forKey: Self.enteringKey) == nil }

    /// Makes the live settings `account`'s. `saved`: every account on this
    /// device. `settingKeys`: where the synced settings of a server entry are
    /// kept. False if the settings stay as they are (`claim`).
    func enter(_ account: SettingsSyncAccount, saved: [SettingsSyncAccount], settingKeys: (String) -> [String]) -> Bool {
        let isEntering = defaults.string(forKey: Self.enteringKey) != nil
        guard owner != nil || isEntering else {
            claim(for: account, saved: saved, settingKeys: settingKeys)
            return false
        }

        var profiles = self.profiles
        if !isEntering, let leaving = owner.flatMap(SettingsSyncAccount.init(key:)) {
            profiles[leaving.key] = contents(of: settingKeys(leaving.serverID) + Self.stateKeys)
        }
        // Signing out removes the entry and signing in again makes a new one:
        // the same user finds their settings there.
        let candidates = ([owner].compactMap { $0 } + profiles.keys.sorted()).compactMap(SettingsSyncAccount.init(key:))
        if profiles[account.key] == nil, let earlier = candidates.first(where: { candidate in
            candidate.userID == account.userID && candidate.serverID != account.serverID
                && !saved.contains { $0.serverID == candidate.serverID }
        }) {
            profiles[account.key] = profiles.removeValue(forKey: earlier.key)
                .map { Self.renamed($0, from: earlier.serverID, to: account.serverID) }
        }
        defaults.set(profiles, forKey: Self.profilesKey)

        // An account never seen here has no profile and gets the app's
        // defaults, as on a device of its own, not the last account's choices.
        let profile = profiles[account.key] ?? [:]
        defaults.set(account.key, forKey: Self.enteringKey)
        for key in settingKeys(account.serverID) + Self.stateKeys {
            if let value = profile[key] {
                defaults.set(value, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        defaults.set(account.key, forKey: Self.ownerKey)
        defaults.removeObject(forKey: Self.enteringKey)
        return true
    }

    /// An install from before settings were kept per account: nobody knows
    /// who made the choices on it. Every account it has keeps seeing them
    /// (nothing on screen changes), but their stamps go, so none is written
    /// to anybody's account and a stored entry wins over them.
    private func claim(for account: SettingsSyncAccount, saved: [SettingsSyncAccount], settingKeys: (String) -> [String]) {
        var profiles = self.profiles
        for other in saved where other != account {
            profiles[other.key] = contents(of: settingKeys(other.serverID))
        }
        defaults.set(profiles, forKey: Self.profilesKey)
        Self.stateKeys.forEach(defaults.removeObject(forKey:))
        defaults.set(account.key, forKey: Self.ownerKey)
    }

    private var profiles: [String: [String: Any]] {
        defaults.dictionary(forKey: Self.profilesKey) as? [String: [String: Any]] ?? [:]
    }

    private func contents(of keys: [String]) -> [String: Any] {
        Dictionary(keys.compactMap { key in defaults.object(forKey: key).map { (key, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    /// iPhone/iPad/Mac keep rows, and their stamps, under the entry's id.
    private static func renamed(_ profile: [String: Any], from old: String, to new: String) -> [String: Any] {
        Dictionary(profile.map { key, value in
            let inner = (value as? [String: Any]).map { renamed($0, from: old, to: new) as Any }
            return (key.replacingOccurrences(of: old, with: new), inner ?? value)
        }, uniquingKeysWith: { first, _ in first })
    }
}
