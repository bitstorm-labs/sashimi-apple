import Foundation

/// What each saved server knows this device by (#1109).
///
/// A Keychain item per entry, beside its token, and not a field of the saved
/// list: an earlier version that rewrites the list would drop the field. An
/// entry without one shares the install's id, as every entry did before.
/// Nothing writes one yet.
enum ServerDeviceID {
    static let keyPrefix = "deviceId."

    /// The id that goes with every request for the entry.
    static func sent(to serverID: String) -> String {
        KeychainHelper.get(forKey: keyPrefix + serverID) ?? JellyfinClient.installDeviceId()
    }

    /// The entry is gone.
    static func forget(_ serverID: String) {
        KeychainHelper.delete(forKey: keyPrefix + serverID)
    }
}
