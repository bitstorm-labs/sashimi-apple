import Foundation

/// What each saved server knows this device by (#1109).
///
/// Every sign-in uses an id of its own, and the entry takes it over together
/// with the token: signing in to one entry then doesn't end the session of
/// another entry on the same server. An entry without one, saved by an earlier
/// version, shares the install's id until its next sign-in.
///
/// A Keychain item per entry, beside its token, and not a field of the saved
/// list: an earlier version that rewrites the list would drop the field.
enum ServerDeviceID {
    static let keyPrefix = "deviceId."

    /// One for a single sign-in, from its first request to its last.
    static func fresh() -> String { UUID().uuidString }

    /// The id that goes with every request for the entry.
    static func sent(to serverID: String) -> String {
        KeychainHelper.get(forKey: keyPrefix + serverID) ?? JellyfinClient.installDeviceId()
    }

    static func lookup(_ serverID: String) -> KeychainHelper.Lookup {
        KeychainHelper.lookup(forKey: keyPrefix + serverID)
    }

    static func save(_ id: String, for serverID: String) -> Bool {
        KeychainHelper.save(id, forKey: keyPrefix + serverID)
    }

    /// The entry is gone.
    static func forget(_ serverID: String) {
        KeychainHelper.delete(forKey: keyPrefix + serverID)
    }

    /// Ids of servers that never got into the list. `listed` is a saved list that could be
    /// read. Call it where no sign-in can be between its saves.
    static func forgetAll(except listed: [ServerConfig]) {
        let kept = Set(listed.map { keyPrefix + $0.id })
        for key in KeychainHelper.keys(withPrefix: keyPrefix) where !kept.contains(key) {
            KeychainHelper.delete(forKey: key)
        }
    }
}
