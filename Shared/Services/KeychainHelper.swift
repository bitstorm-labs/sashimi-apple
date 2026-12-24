import Foundation
import Security
import os

enum KeychainHelper {
    private static let service = "com.sashimi.jellyfin"
    private static let logger = Logger(subsystem: "com.mondominator.sashimi", category: "Keychain")

#if targetEnvironment(simulator)
    // Simulator builds do not have a stable application access group when the
    // app is installed without signing. Keep a local-only fallback so both
    // Debug and Release simulator runs survive relaunches. Device builds never
    // compile this path and continue to use the Keychain exclusively.
    private static let simulatorFallbackPrefix = "debug.simulator.credential."
#endif

#if targetEnvironment(simulator)
    private static let simulatorFallbackMarkPrefix = "debug.simulator.mark."

    private static func saveSimulatorFallback(_ value: String, forKey key: String, mark: Data?) {
        if let mark { UserDefaults.standard.set(mark, forKey: simulatorFallbackMarkPrefix + key) }
        UserDefaults.standard.set(value, forKey: simulatorFallbackPrefix + key)
    }

    private static func clearSimulatorFallback(forKey key: String) {
        UserDefaults.standard.removeObject(forKey: simulatorFallbackPrefix + key)
        UserDefaults.standard.removeObject(forKey: simulatorFallbackMarkPrefix + key)
    }
#endif

    /// Writes `value`. A change of a token or device id also drops the image pipeline's
    /// cached credentials (`SashimiImagePipeline.credentialsChanged`).
    ///
    /// `mark` is kept on the same item and written together with the value
    /// (`ServerToken`). Without one, whatever the item has stays.
    static func save(_ value: String, forKey key: String, mark: Data? = nil) -> Bool {
        defer { noteChange(forKey: key) }
        return write(value, forKey: key, mark: mark)
    }

    private static func noteChange(forKey key: String) {
        guard key.hasPrefix("accessToken") || key.hasPrefix(ServerDeviceID.keyPrefix) else { return }
        SashimiImagePipeline.credentialsChanged()
    }

    private static func write(_ value: String, forKey key: String, mark: Data?) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]

        // ...ThisDeviceOnly: the access token must not travel in an encrypted
        // iCloud backup to a different device. Staying on AfterFirstUnlock
        // (rather than WhenUnlocked) is deliberate -- tvOS reads the token
        // before any user interaction on cold boot, and WhenUnlocked has no
        // meaning on a device with no passcode.
        var addAttributes = query
        addAttributes[kSecValueData as String] = data
        addAttributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        addAttributes[kSecAttrGeneric as String] = mark
        let status = SecItemAdd(addAttributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            // Update in place rather than delete-then-add so a failed write
            // can't destroy the existing value.
            //
            // Accessibility is restated here on purpose: an item created by an
            // older build carries the old class forever otherwise, so existing
            // installs would never pick up ThisDeviceOnly.
            var update: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
            update[kSecAttrGeneric as String] = mark
            let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
            if updateStatus == errSecSuccess {
#if targetEnvironment(simulator)
                clearSimulatorFallback(forKey: key)
#endif
                return true
            }
#if targetEnvironment(simulator)
            if updateStatus == errSecMissingEntitlement {
                saveSimulatorFallback(value, forKey: key, mark: mark)
                logger.debug("Keychain unavailable in simulator; saved credential in the local simulator store")
                return true
            }
#endif
            logger.error("Keychain update failed (status: \(updateStatus))")
            return false
        }
        if status == errSecSuccess {
#if targetEnvironment(simulator)
            clearSimulatorFallback(forKey: key)
#endif
            return true
        }
#if targetEnvironment(simulator)
        if status == errSecMissingEntitlement {
            saveSimulatorFallback(value, forKey: key, mark: mark)
            logger.debug("Keychain unavailable in simulator; saved credential in the local simulator store")
            return true
        }
#endif
        logger.error("Keychain save failed (status: \(status))")
        return false
    }

    /// A read that tells "there is no such item" from "the Keychain could
    /// not answer" (locked before first unlock after a reboot, interaction
    /// not allowed in an extension). `get` folds both into nil; a caller that
    /// cleans up on a missing item must use this, or a transient failure
    /// deletes a real sign-in.
    enum Lookup: Equatable {
        case found(String)
        case notFound
        case unavailable(OSStatus)
    }

    static func lookup(forKey key: String) -> Lookup { lookupWithMark(forKey: key).item }

    /// One read, so a value never comes with another one's mark.
    static func lookupWithMark(forKey key: String) -> (item: Lookup, mark: Data?) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let found = result as? [String: Any],
           let data = found[kSecValueData as String] as? Data, let value = String(data: data, encoding: .utf8) {
            return (.found(value), found[kSecAttrGeneric as String] as? Data)
        }
#if targetEnvironment(simulator)
        if let value = UserDefaults.standard.string(forKey: simulatorFallbackPrefix + key) {
            return (.found(value), UserDefaults.standard.data(forKey: simulatorFallbackMarkPrefix + key))
        }
        if status == errSecMissingEntitlement { return (.notFound, nil) }
#endif
        if status == errSecItemNotFound { return (.notFound, nil) }
        return (.unavailable(status), nil)
    }

    /// The keys that start with `prefix`; none if the Keychain can't answer.
    static func keys(withPrefix prefix: String) -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: AnyObject?
        SecItemCopyMatching(query as CFDictionary, &result)
        var keys = (result as? [[String: Any]] ?? []).compactMap { $0[kSecAttrAccount as String] as? String }
#if targetEnvironment(simulator)
        keys += UserDefaults.standard.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(simulatorFallbackPrefix) }
            .map { String($0.dropFirst(simulatorFallbackPrefix.count)) }
#endif
        return keys.filter { $0.hasPrefix(prefix) }
    }

    static func get(forKey key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
#if targetEnvironment(simulator)
            let fallbackKey = simulatorFallbackPrefix + key
            let fallbackValue = UserDefaults.standard.string(forKey: fallbackKey)
            if let fallbackValue {
                return fallbackValue
            }
            if status == errSecMissingEntitlement {
                logger.debug("Keychain unavailable in simulator and no local credential was saved")
                return nil
            }
#endif
            if status != errSecItemNotFound {
                logger.error("Keychain read failed (status: \(status))")
            }
            return nil
        }

        return value
    }

    @discardableResult
    static func delete(forKey key: String) -> Bool {
        defer { noteChange(forKey: key) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]

        let status = SecItemDelete(query as CFDictionary)
        let deleted = status == errSecSuccess || status == errSecItemNotFound
#if targetEnvironment(simulator)
        clearSimulatorFallback(forKey: key)
        if status == errSecMissingEntitlement {
            return true
        }
#endif
        if !deleted {
            logger.error("Keychain delete failed (status: \(status))")
        }
        return deleted
    }
}
