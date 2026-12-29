import Foundation

/// Whether a failed download is worth trying again by itself.
enum DownloadFailureKind: Equatable {
    /// Network trouble, a server hiccup, an interrupted task.
    case transient
    /// Retrying would fail the same way: the item is gone, access is denied,
    /// the device is full, the server isn't set up.
    case permanent
}

/// Failed downloads retry by themselves after 1, 5 and 30 minutes. After that
/// they stay failed, with one more try each time the app returns to the
/// foreground (`DownloadRetryStore.rearmExhausted`). Only transient failures
/// retry, and only while downloads may use the current network.
enum DownloadRetryPolicy {
    static let delays: [TimeInterval] = [60, 5 * 60, 30 * 60]

    /// The least time between two foreground tries of a download that is out
    /// of retries: the back-off's longest wait. Switching apps back and forth
    /// (or a click on the Mac window) must not hammer the server.
    static let foregroundRetryInterval: TimeInterval = 30 * 60

    /// The wait before the next automatic retry once a download has failed
    /// `failures` times in a row, or nil when the retries are used up.
    static func delay(afterFailure failures: Int) -> TimeInterval? {
        guard failures >= 1, failures <= delays.count else { return nil }
        return delays[failures - 1]
    }

    static func classify(httpStatusCode code: Int) -> DownloadFailureKind {
        switch code {
        case 408, 429: return .transient // timeout, rate limited
        case 400..<500: return .permanent // 401/403/404 and friends
        default: return .transient // 5xx and anything unexpected
        }
    }

    static func classify(error: Error) -> DownloadFailureKind {
        if let jellyfin = error as? JellyfinError {
            switch jellyfin {
            case .httpError(let code), .serverMessage(let code, _):
                return classify(httpStatusCode: code)
            case .notConfigured, .invalidCredentials, .signInNotAllowed, .sessionExpired, .invalidURL, .nonPlayableItem:
                return .permanent
            case .networkError(let underlying):
                return classify(error: underlying)
            default:
                return .transient
            }
        }

        if error is PlexDownloadRefusal { return .permanent }
        if let plex = error as? PlexError {
            switch plex {
            case .httpStatus(let code): return classify(httpStatusCode: code)
            case .network, .decoding: return .transient
            case .notSignedIn, .unauthorized, .remotePlaybackRefused, .unsupported: return .permanent
            }
        }

        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileWriteOutOfSpaceError {
            return .permanent
        }
        guard nsError.domain == NSURLErrorDomain else { return .transient }
        switch nsError.code {
        case NSURLErrorBadURL, NSURLErrorUnsupportedURL,
             NSURLErrorUserAuthenticationRequired, NSURLErrorUserCancelledAuthentication,
             NSURLErrorNoPermissionsToReadFile, NSURLErrorFileDoesNotExist,
             NSURLErrorCannotCreateFile, NSURLErrorCannotWriteToFile,
             NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
             NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired,
             NSURLErrorAppTransportSecurityRequiresSecureConnection:
            return .permanent
        default:
            return .transient
        }
    }

    /// "Retrying in 5 min" for a scheduled retry; "Will retry on Wi-Fi" when
    /// it is due but the network rules hold it back.
    static func label(nextRetryAt: Date, now: Date, waitReason: DownloadWaitReason?) -> String {
        let remaining = nextRetryAt.timeIntervalSince(now)
        guard remaining > 0 else {
            switch waitReason {
            case .offline: return String(localized: "Will retry when online")
            case .cellular: return String(localized: "Will retry on Wi-Fi")
            case .lowDataMode: return String(localized: "Will retry off Low Data Mode")
            case nil: return String(localized: "Retrying…")
            }
        }
        let minutes = Int((remaining / 60).rounded(.up))
        return String(localized: "Retrying in \(minutes) min")
    }
}

/// One download's automatic-retry state, persisted so a relaunch can neither
/// reset the count into an endless loop nor forget a scheduled retry.
struct DownloadRetryEntry: Codable, Equatable {
    let itemId: String
    let serverID: String?
    /// Consecutive transient failures.
    var failures: Int
    /// When the next automatic retry is due; nil once they are used up.
    var nextRetryAt: Date?
    /// The latest failure; nil in entries saved before this was recorded.
    var lastFailedAt: Date?
}

/// Retry entries keyed by download record ID ("server:item"), stored as one
/// JSON blob in UserDefaults: no SwiftData schema change.
final class DownloadRetryStore {
    static let defaultsKey = "downloadRetryState"

    private let defaults: UserDefaults
    private(set) var entries: [String: DownloadRetryEntry]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([String: DownloadRetryEntry].self, from: data) {
            entries = decoded
        } else {
            entries = [:]
        }
    }

    static func key(itemId: String, serverID: String?) -> String {
        DownloadRecordKey.make(itemId: itemId, serverID: serverID)
    }

    func entry(itemId: String, serverID: String?) -> DownloadRetryEntry? {
        entries[Self.key(itemId: itemId, serverID: serverID)]
    }

    /// Counts a failure and schedules the next retry. A permanent failure
    /// clears the entry: it is left for the user to retry.
    @discardableResult
    func recordFailure(
        itemId: String,
        serverID: String?,
        kind: DownloadFailureKind,
        now: Date = Date()
    ) -> DownloadRetryEntry? {
        let key = Self.key(itemId: itemId, serverID: serverID)
        guard kind == .transient else {
            entries.removeValue(forKey: key)
            persist()
            return nil
        }
        let failures = (entries[key]?.failures ?? 0) + 1
        let entry = DownloadRetryEntry(
            itemId: itemId,
            serverID: serverID,
            failures: failures,
            nextRetryAt: DownloadRetryPolicy.delay(afterFailure: failures).map { now.addingTimeInterval($0) },
            lastFailedAt: now
        )
        entries[key] = entry
        persist()
        return entry
    }

    /// Entries whose retry is due at `now`.
    func due(at now: Date) -> [DownloadRetryEntry] {
        entries.values
            .filter { ($0.nextRetryAt ?? .distantFuture) <= now }
            .sorted { ($0.nextRetryAt ?? .distantFuture) < ($1.nextRetryAt ?? .distantFuture) }
    }

    /// The app is in the foreground again: each download that has used up its
    /// retries is due for one more. The failure count is kept, so a try that
    /// fails goes straight back to "used up" instead of starting the back-off
    /// over. Retries still scheduled are not touched, and a permanent failure
    /// (deleted, not permitted, no space) has no entry to re-arm.
    /// `canRetry`: false for a server that is signed out. Its entries stay as
    /// they are for the first return after signing in.
    func rearmExhausted(now: Date = Date(), canRetry: (DownloadRetryEntry) -> Bool = { _ in true }) {
        var changed = false
        let tooSoon = 0..<DownloadRetryPolicy.foregroundRetryInterval
        for (key, entry) in entries where entry.nextRetryAt == nil {
            // A failure dated in the future (the clock was set back) is not
            // recent: waiting for the clock to catch up could take years.
            if let last = entry.lastFailedAt, tooSoon.contains(now.timeIntervalSince(last)) { continue }
            guard canRetry(entry) else { continue }
            entries[key]?.nextRetryAt = now
            changed = true
        }
        if changed { persist() }
    }

    /// The earliest retry still in the future.
    func nextRetryDate(after now: Date) -> Date? {
        entries.values.compactMap(\.nextRetryAt).filter { $0 > now }.min()
    }

    /// The download finished, was deleted, or the user retried it by hand.
    func clear(itemId: String, serverID: String?) {
        guard entries.removeValue(forKey: Self.key(itemId: itemId, serverID: serverID)) != nil else { return }
        persist()
    }

    func clearAll() {
        entries = [:]
        persist()
    }

    /// A legacy record was bound to a server (`DownloadKeyMigration`): its
    /// entry moves to the server's key with its count and schedule intact.
    /// An entry already under the new key wins.
    func rebind(itemId: String, to serverID: String) {
        guard let entry = entries.removeValue(forKey: Self.key(itemId: itemId, serverID: nil)) else { return }
        let newKey = Self.key(itemId: itemId, serverID: serverID)
        if entries[newKey] == nil {
            entries[newKey] = DownloadRetryEntry(
                itemId: itemId,
                serverID: serverID,
                failures: entry.failures,
                nextRetryAt: entry.nextRetryAt,
                lastFailedAt: entry.lastFailedAt
            )
        }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
