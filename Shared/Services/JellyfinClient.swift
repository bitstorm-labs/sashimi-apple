import Foundation
import Security
import CryptoKit
import os

// swiftlint:disable type_body_length file_length
// JellyfinClient handles all Jellyfin API endpoints - splitting would fragment the API layer

// MARK: - Certificate Trust Settings

/// UserDefaults keys shared between the main-actor settings object and the
/// (background-queue) URLSession certificate delegate.
enum CertificateTrustKeys {
    static let selfSignedHosts = "selfSignedAllowedHosts"
    static let expiredHosts = "expiredAllowedHosts"
    static let trustedHosts = "trustedHosts"
    static let fingerprints = "trustedHostCertFingerprints"
    // Older builds stored the allowances as single global Bools that applied
    // to every host. These keys only exist until migration runs.
    static let legacySelfSigned = "allowSelfSignedCerts"
    static let legacyExpired = "allowExpiredCerts"
}

/// The per-host pinned leaf fingerprints.
///
/// Reads and compare-and-set run on an in-memory copy under one lock, so
/// racing first challenges (several session queues at once) can't both win.
/// The copy is written to UserDefaults on a serial queue, never while the
/// lock is held: `UserDefaults.set` from a background thread waits for the
/// main-queue `didChangeNotification` observer (SettingsSyncService), so
/// writing under the lock deadlocked whenever the main thread was waiting
/// for the same lock (seen as a hung tvOS test run).
enum CertificatePins {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String]?
    private static let persistQueue = DispatchQueue(label: "com.mondominator.sashimi.certificate-pins")

    static func pin(for host: String) -> String? {
        lock.withLock { loaded()[host] }
    }

    static func set(_ fingerprint: String?, for host: String) {
        lock.withLock { write(fingerprint, for: host) }
    }

    /// Compare-and-set: pins `fingerprint` only if the host's pin is still
    /// `expected` (nil: none yet). Two first challenges racing with different
    /// certificates can't both win; the loser is refused.
    static func replace(_ expected: String?, with fingerprint: String, for host: String) -> Bool {
        lock.withLock {
            let current = loaded()[host]
            guard current == expected else { return current == fingerprint }
            write(fingerprint, for: host)
            return true
        }
    }

    /// Runs `body` once every write so far has reached UserDefaults (tests).
    /// Never wait for it synchronously on the main thread: the write itself
    /// waits for the main queue.
    static func afterPersistence(_ body: @escaping @Sendable () -> Void) {
        persistQueue.async(execute: body)
    }

    /// Under `lock`.
    private static func loaded() -> [String: String] {
        if let cache { return cache }
        let stored = (UserDefaults.standard.dictionary(forKey: CertificateTrustKeys.fingerprints) as? [String: String]) ?? [:]
        cache = stored
        return stored
    }

    /// Under `lock`. Enqueued in order, so the last write wins on disk too.
    private static func write(_ fingerprint: String?, for host: String) {
        var pins = loaded()
        pins[host] = fingerprint
        cache = pins
        persistQueue.async { UserDefaults.standard.set(pins, forKey: CertificateTrustKeys.fingerprints) }
    }

    /// Whether any exception is granted for `host`, read straight from the
    /// lists. Unlike `CertificateValidationDelegate.hostAllowance` it never
    /// migrates a legacy global flag, so it is safe for a host the system
    /// already trusts.
    static func hasException(_ host: String) -> Bool {
        let defaults = UserDefaults.standard
        return [CertificateTrustKeys.trustedHosts, CertificateTrustKeys.selfSignedHosts, CertificateTrustKeys.expiredHosts]
            .contains { ((defaults.array(forKey: $0) as? [String]) ?? []).contains(host) }
    }
}

@MainActor
class CertificateTrustSettings: ObservableObject {
    static let shared = CertificateTrustSettings()

    // These are a MIRROR of what is on disk, not the source of truth.
    //
    // CertificateValidationDelegate.hostAllowance also writes these keys, from
    // the URLSession delegate queue, when it migrates a legacy global flag onto
    // a host. This object loads its Sets once in init(), so a didSet that wrote
    // `Array(set)` back would overwrite whatever the delegate had added in the
    // meantime -- silently revoking the current server's allowance the next
    // time the user touched any toggle, after which connections just start
    // failing. Mutations therefore go through setAllowance/setTrusted, which
    // read-modify-write the defaults and then re-read the mirror.
    @Published private(set) var selfSignedAllowedHosts: Set<String>
    @Published private(set) var expiredAllowedHosts: Set<String>
    /// Manually trusted hosts. These are pinned to the SHA-256 fingerprint of
    /// the leaf certificate they present on first acceptance.
    @Published private(set) var trustedHosts: Set<String>

    /// Read-modify-write a host list, so a concurrent write from the TLS
    /// delegate queue cannot be clobbered by a stale in-memory copy.
    private func mutateHostList(key: String, host: String, insert: Bool) {
        let defaults = UserDefaults.standard
        var hosts = Set((defaults.array(forKey: key) as? [String]) ?? [])
        if insert { hosts.insert(host) } else { hosts.remove(host) }
        defaults.set(Array(hosts), forKey: key)
        reloadFromDefaults()
    }

    /// Re-reads all three lists from disk. Public so the Settings UI can call
    /// it after a connection attempt, which is when the delegate may have
    /// migrated a legacy flag underneath us.
    func reloadFromDefaults() {
        let defaults = UserDefaults.standard
        selfSignedAllowedHosts = Set((defaults.array(forKey: CertificateTrustKeys.selfSignedHosts) as? [String]) ?? [])
        expiredAllowedHosts = Set((defaults.array(forKey: CertificateTrustKeys.expiredHosts) as? [String]) ?? [])
        trustedHosts = Set((defaults.array(forKey: CertificateTrustKeys.trustedHosts) as? [String]) ?? [])
    }

    func setSelfSignedAllowed(_ allowed: Bool, host: String) {
        mutateHostList(key: CertificateTrustKeys.selfSignedHosts, host: host, insert: allowed)
        if !allowed { dropPinIfUnexcepted(host) }
    }

    func setExpiredAllowed(_ allowed: Bool, host: String) {
        mutateHostList(key: CertificateTrustKeys.expiredHosts, host: host, insert: allowed)
        if !allowed { dropPinIfUnexcepted(host) }
    }

    func setTrusted(_ trusted: Bool, host: String) {
        mutateHostList(key: CertificateTrustKeys.trustedHosts, host: host, insert: trusted)
        if !trusted { dropPinIfUnexcepted(host) }
    }

    /// Drops every exception and the pin for `host` (any letter case): a
    /// removed server's certificate allowances must not outlive it, ready to
    /// accept whatever that address presents next time.
    func forgetHost(_ host: String) {
        let defaults = UserDefaults.standard
        let target = host.lowercased()
        var spellings: Set<String> = [host, target]
        for key in [CertificateTrustKeys.selfSignedHosts, CertificateTrustKeys.expiredHosts, CertificateTrustKeys.trustedHosts] {
            let hosts = (defaults.array(forKey: key) as? [String]) ?? []
            let matching = hosts.filter { $0.lowercased() == target }
            guard !matching.isEmpty else { continue }
            spellings.formUnion(matching)
            defaults.set(hosts.filter { $0.lowercased() != target }, forKey: key)
        }
        for spelling in spellings { CertificatePins.set(nil, for: spelling) }
        reloadFromDefaults()
    }

    /// Once no exception is left for a host, its pin goes too, so granting
    /// one again pins whatever it presents next (a server that renewed its
    /// own certificate: turn the toggle off and on) rather than matching a
    /// stale fingerprint forever. Every exception shares the one pin.
    private func dropPinIfUnexcepted(_ host: String) {
        guard !selfSignedAllowedHosts.contains(host), !expiredAllowedHosts.contains(host),
              !trustedHosts.contains(host) else { return }
        CertificatePins.set(nil, for: host)
    }

    /// Host of the currently configured server; the per-host toggles in the
    /// Settings UI apply to this host.
    var currentHost: String? {
        UserDefaults.standard.string(forKey: "serverURL")
            .flatMap { URL(string: $0) }?
            .host
    }

    /// Whether the current server's host may use a self-signed certificate.
    /// (Settings-UI convenience over the per-host set.)
    var allowSelfSigned: Bool {
        get {
            guard let host = currentHost else { return false }
            return selfSignedAllowedHosts.contains(host)
        }
        set {
            guard let host = currentHost else { return }
            setSelfSignedAllowed(newValue, host: host)
        }
    }

    /// Whether the current server's host may use an expired certificate.
    var allowExpiredCerts: Bool {
        get {
            guard let host = currentHost else { return false }
            return expiredAllowedHosts.contains(host)
        }
        set {
            guard let host = currentHost else { return }
            setExpiredAllowed(newValue, host: host)
        }
    }

    init() {
        let defaults = UserDefaults.standard
        self.selfSignedAllowedHosts = Set((defaults.array(forKey: CertificateTrustKeys.selfSignedHosts) as? [String]) ?? [])
        self.expiredAllowedHosts = Set((defaults.array(forKey: CertificateTrustKeys.expiredHosts) as? [String]) ?? [])
        self.trustedHosts = Set((defaults.array(forKey: CertificateTrustKeys.trustedHosts) as? [String]) ?? [])
        migrateLegacyGlobalFlags()
    }

    /// Folds the old global allow-flags into the current server's host (the
    /// only server the app can have been talking to) so existing connections
    /// keep working, then clears them. If no server is configured yet the
    /// flags stay put and CertificateValidationDelegate migrates them on the
    /// first challenge instead.
    private func migrateLegacyGlobalFlags() {
        let defaults = UserDefaults.standard
        let legacySelfSigned = defaults.bool(forKey: CertificateTrustKeys.legacySelfSigned)
        let legacyExpired = defaults.bool(forKey: CertificateTrustKeys.legacyExpired)
        guard legacySelfSigned || legacyExpired, let host = currentHost else { return }

        // Must go through mutateHostList: the Sets are a mirror now, so a bare
        // insert would update memory, never reach disk, and then the legacy
        // flags below get cleared -- losing the allowance on the next launch.
        if legacySelfSigned {
            mutateHostList(key: CertificateTrustKeys.selfSignedHosts, host: host, insert: true)
        }
        if legacyExpired {
            mutateHostList(key: CertificateTrustKeys.expiredHosts, host: host, insert: true)
        }
        defaults.removeObject(forKey: CertificateTrustKeys.legacySelfSigned)
        defaults.removeObject(forKey: CertificateTrustKeys.legacyExpired)
    }

    func untrustHost(_ host: String) {
        setTrusted(false, host: host)
    }

    func isHostTrusted(_ host: String) -> Bool {
        trustedHosts.contains(host)
    }
}

// MARK: - URLSession Delegate for Certificate Validation

final class CertificateValidationDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let allowSelfSigned: (String) -> Bool
    private let allowExpired: (String) -> Bool
    private let isHostTrusted: (String) -> Bool
    /// Any exception for the host, without migrating legacy flags.
    private let hasException: (String) -> Bool
    private let pinnedFingerprint: (String) -> String?
    /// (host, expected current pin, new pin) -> whether it is now pinned to the new one.
    private let replacePin: (String, String?, String) -> Bool
    private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "CertificateValidation")
    /// Hosts whose last challenge this delegate refused. A refused challenge
    /// surfaces as `URLError.cancelled`, which reads like the user giving up;
    /// `rejectedServerTrust(for:)` lets a caller report it as the certificate
    /// failure it was (#999). Only Set operations happen under the lock.
    private let rejectionLock = NSLock()
    private var rejectedHosts: Set<String> = []

    /// Whether the last certificate `host` presented was refused.
    func rejectedServerTrust(for host: String) -> Bool {
        let key = host.lowercased()
        return rejectionLock.withLock { rejectedHosts.contains(key) }
    }

    private func noteTrust(rejected: Bool, host: String) {
        let key = host.lowercased()
        rejectionLock.withLock {
            if rejected { rejectedHosts.insert(key) } else { rejectedHosts.remove(key) }
        }
    }

    init(
        allowSelfSigned: @escaping (String) -> Bool,
        allowExpired: @escaping (String) -> Bool,
        isHostTrusted: @escaping (String) -> Bool,
        hasException: @escaping (String) -> Bool,
        pinnedFingerprint: @escaping (String) -> String?,
        replacePin: @escaping (String, String?, String) -> Bool
    ) {
        self.allowSelfSigned = allowSelfSigned
        self.allowExpired = allowExpired
        self.isHostTrusted = isHostTrusted
        self.hasException = hasException
        self.pinnedFingerprint = pinnedFingerprint
        self.replacePin = replacePin
    }

    /// Per-host allowance lookup with legacy fallback: if the old global Bool
    /// is still set (settings object never initialized to migrate it), honor
    /// it once and migrate it to this host so it becomes host-scoped -- but
    /// only for the host of the server the old build was signed in to
    /// (`serverURL`), the one host the flag was ever meant for. Any other
    /// host failing trust (an artwork host, another server) gets nothing.
    static func hostAllowance(host: String, listKey: String, legacyKey: String) -> Bool {
        let defaults = UserDefaults.standard
        var hosts = (defaults.array(forKey: listKey) as? [String]) ?? []
        if hosts.contains(host) {
            return true
        }
        let legacyServerHost = defaults.string(forKey: "serverURL").flatMap(URL.init(string:))?.host?.lowercased()
        if defaults.bool(forKey: legacyKey), legacyServerHost == host.lowercased() {
            hosts.append(host)
            defaults.set(hosts, forKey: listKey)
            defaults.removeObject(forKey: legacyKey)
            return true
        }
        return false
    }

    /// Task-level variant. Nuke's `DataLoader` forwards auth challenges through
    /// `URLSessionTaskDelegate`, not the session-level method, so without this
    /// the image pipeline would fall back to default handling — and every image
    /// on a self-signed server would fail while the API worked fine.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        urlSession(session, didReceive: challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        let host = challenge.protectionSpace.host

        var error: CFError?
        let isValid = SecTrustEvaluateWithError(serverTrust, &error)
        let fingerprint = Self.leafCertificateFingerprint(of: serverTrust)
        // The allowances are read only for a certificate the system refused:
        // their lookup can migrate a legacy global flag onto this host, which
        // must not happen to a host that never needed it.
        let pinned = pinnedFingerprint(host)
        // A valid certificate on an excepted host with no pin yet becomes the
        // pin, so a later untrusted one is refused instead of pinned. The
        // lookup here never migrates a legacy flag (see `hasException`).
        let facts = isValid
            ? TrustFacts(systemTrusted: true, fingerprint: fingerprint,
                         hostTrusted: pinned == nil && hasException(host), pinned: pinned)
            : TrustFacts(
                failure: Self.failure(of: error),
                fingerprint: fingerprint,
                hostTrusted: isHostTrusted(host),
                selfSignedAllowed: allowSelfSigned(host),
                expiredAllowed: allowExpired(host),
                pinned: pinned
            )
        let decision = Self.decide(facts)
        // mpv verifies its own connections against this host's system anchor (MPVTLS).
        if isValid, decision != .reject { TLSAnchorStore.recordSystemTrusted(serverTrust, host: host) }
        switch decision {
        case .accept:
            noteTrust(rejected: false, host: host)
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
        case .pinAndAccept(let fingerprint):
            if replacePin(host, pinned, fingerprint) {
                noteTrust(rejected: false, host: host)
                completionHandler(.useCredential, URLCredential(trust: serverTrust))
            } else {
                noteTrust(rejected: true, host: host)
                logger.error("Rejecting certificate for \(host, privacy: .private(mask: .hash)): another certificate was pinned meanwhile")
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        case .reject:
            noteTrust(rejected: true, host: host)
            logger.error("Rejecting certificate for \(host, privacy: .private(mask: .hash)): \(error.map { String(describing: $0) } ?? "certificate changed since it was accepted", privacy: .public)")
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    /// Why system trust failed, by error domain + Security framework codes.
    /// (An older check compared SecTrustResultType constants (3, 5) against
    /// CFError codes, which are OSStatus values -- they never matched.)
    enum TrustFailure: Equatable {
        /// Untrusted or incomplete chain: the self-signed case.
        case untrustedRoot
        case expired
        case other
    }

    /// What one challenge knows about the host and its certificate.
    struct TrustFacts: Equatable {
        var systemTrusted = false
        var failure: TrustFailure = .other
        /// The presented leaf (`leafCertificateFingerprint`).
        var fingerprint: String?
        var hostTrusted = false
        var selfSignedAllowed = false
        var expiredAllowed = false
        /// The leaf pinned for this host, if any.
        var pinned: String?
    }

    enum TrustDecision: Equatable {
        case accept
        /// Accept, and remember this leaf: from now on the host must present it.
        case pinAndAccept(String)
        case reject
    }

    static func failure(of error: CFError?) -> TrustFailure {
        guard let nsError = error.map({ $0 as Error as NSError }), nsError.domain == NSOSStatusErrorDomain else {
            return .other
        }
        switch OSStatus(truncatingIfNeeded: nsError.code) {
        case errSecNotTrusted, errSecCreateChainFailed, errSSLXCertChainInvalid: return .untrustedRoot
        case errSecCertificateExpired: return .expired
        default: return .other
        }
    }

    /// The whole TLS policy, pure so it can be table-tested.
    ///
    /// A certificate the system trusts is always accepted (a host that moved
    /// from its own certificate to a CA-issued one keeps working, and its pin
    /// follows the new leaf). Otherwise an exception the person granted --
    /// "trusted host", "allow self-signed", "allow expired" -- accepts only
    /// the leaf certificate the host presented when first accepted (trust on
    /// first use). An exception used to accept ANY certificate for the host,
    /// so anyone on the network could present their own and read the
    /// password and token.
    static func decide(_ facts: TrustFacts) -> TrustDecision {
        if facts.systemTrusted {
            guard let fingerprint = facts.fingerprint else { return .accept }
            if let pinned = facts.pinned {
                return pinned == fingerprint ? .accept : .pinAndAccept(fingerprint)
            }
            // An excepted host's first certificate is pinned even when it is
            // valid; left unpinned, the first untrusted one would become the pin.
            let excepted = facts.hostTrusted || facts.selfSignedAllowed || facts.expiredAllowed
            return excepted ? .pinAndAccept(fingerprint) : .accept
        }
        let excepted: Bool
        switch facts.failure {
        case .untrustedRoot: excepted = facts.hostTrusted || facts.selfSignedAllowed
        case .expired: excepted = facts.hostTrusted || facts.expiredAllowed
        case .other: excepted = facts.hostTrusted
        }
        guard excepted, let fingerprint = facts.fingerprint else { return .reject }
        guard let pinned = facts.pinned else { return .pinAndAccept(fingerprint) }
        return pinned == fingerprint ? .accept : .reject
    }

    /// SHA-256 of the leaf certificate's DER encoding, as lowercase hex.
    static func leafCertificateFingerprint(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            return nil
        }
        let der = SecCertificateCopyData(leaf) as Data
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Bandwidth Probe

/// Measures *sustained* download throughput by streaming the server's
/// BitrateTest response and timing only the steady-state window — discarding a
/// warm-up so TCP slow-start and Wi-Fi burst buffering don't inflate the
/// reading.
///
/// The old probe timed a single 8 MB `data(for:)`. On strong Wi-Fi that whole
/// download finished *inside* the ramp, so it reported the burst peak
/// (~77 Mbps), not what the link could hold — and Auto then tried to stream a
/// 66 Mbps 4K source the link stalled on. Streaming a larger sample and
/// ignoring the first `warmup` seconds reports the rate the link actually
/// sustains, which is what the copy-vs-transcode decision needs.
///
/// Stops at whichever of `maxBytes` / `maxDuration` comes first, so fast links
/// get a big enough sample and slow links never hit the request timeout.
///
/// A fast link can deliver the whole sample before the warm-up window ends
/// (25 MB in under a second is anything above ~200 Mbps). There is no
/// steady-state window to time then, so the *whole* transfer is timed from
/// its first byte instead. That reading includes the slow-start ramp, so it
/// can only under-read the link, never inflate it, and every such link sits
/// at or above the Auto ceiling anyway. This used to return nil: a gigabit
/// Apple TV never got a measurement and retried a 50 MB probe three times on
/// every launch.
final class SustainedBandwidthProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// What one probe produced: the reading (nil when nothing trustworthy was
    /// measured) and how many bytes it cost, so the caller can bound the data
    /// spent across retries.
    struct Outcome: Equatable, Sendable {
        let bitsPerSecond: Int?
        let bytesReceived: Int
    }

    /// Default sample cap. Large enough that any link below the Auto ceiling
    /// (100 Mbps) still gets a steady-state window after the warm-up.
    static let defaultMaxBytes = 25_000_000
    /// A whole-transfer reading needs at least this much data behind it.
    static let minimumWholeTransferBytes = 1_000_000

    /// The client's certificate trust policy; nil takes the system's (Plex).
    private let authDelegate: CertificateValidationDelegate?
    /// Tests' stub protocols, put in front of the probe's own session.
    private let protocolClasses: [AnyClass]
    private let warmup: TimeInterval
    private let maxDuration: TimeInterval
    private let maxBytes: Int

    private let lock = NSLock()
    private var start: Date?
    private var warmupEnd: Date?
    private var warmupEndBytes = 0
    private var received = 0
    private var reachedByteCap = false
    private var finished = false
    private var continuation: CheckedContinuation<Outcome, Never>?
    /// Set by the task's cancellation handler, under `lock`.
    private var cancelled = false
    /// The download once it exists, so cancellation can stop it.
    private var download: URLSessionDataTask?

    init(authDelegate: CertificateValidationDelegate?,
         protocolClasses: [AnyClass] = JellyfinClient.testURLProtocolClasses,
         warmup: TimeInterval = 1.0,
         maxDuration: TimeInterval = 5.0,
         maxBytes: Int = SustainedBandwidthProbe.defaultMaxBytes) {
        self.authDelegate = authDelegate
        self.protocolClasses = protocolClasses
        self.warmup = warmup
        self.maxDuration = maxDuration
        self.maxBytes = maxBytes
    }

    /// bits/sec from the steady-state sample, or nil if the sample is too small
    /// or too brief to trust.
    static func bitsPerSecond(measuredBytes: Int, seconds: TimeInterval) -> Int? {
        guard measuredBytes > 0, seconds >= 0.5 else { return nil }
        return Int((Double(measuredBytes) * 8.0) / seconds)
    }

    /// The probe's reading. The steady-state window wins when it is long
    /// enough to trust. Otherwise, a transfer that *completed* (reached the
    /// byte cap, or the server finished the body) is timed whole from its
    /// first byte: the link moved the full sample faster than the warm-up,
    /// which is a measurement, not a failure. A transfer cut short by an error
    /// before then says nothing and stays nil.
    static func bitsPerSecond(
        totalBytes: Int,
        totalSeconds: TimeInterval,
        steadyBytes: Int,
        steadySeconds: TimeInterval,
        transferCompleted: Bool
    ) -> Int? {
        if let steady = bitsPerSecond(measuredBytes: steadyBytes, seconds: steadySeconds) {
            return steady
        }
        guard transferCompleted, totalBytes >= minimumWholeTransferBytes else { return nil }
        // A sub-millisecond total is a buffered burst, not a timing: floor it
        // so the reading is huge (and clamped by Auto) rather than infinite.
        let seconds = max(totalSeconds, 0.001)
        return Int((Double(totalBytes) * 8.0) / seconds)
    }

    func run(request: URLRequest) async -> Outcome {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = maxDuration + 10
        config.timeoutIntervalForResource = maxDuration + 15
        config.urlCache = nil
        config.protocolClasses = protocolClasses + (config.protocolClasses ?? [])
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        // Cancelling the probe task (a server switch replaces it) stops the
        // download at once. It used to run on, up to 25 MB, to its timeout.
        //
        // The handler cancels the download, never the session: it runs on
        // whichever thread cancels, and invalidating the session there could
        // land between the check below and `dataTask(with:)`, which raises an
        // Objective-C exception (a task made in an invalidated session) that
        // nothing can catch. Only this function invalidates the session, once
        // the continuation has resumed. The flag and the task are handed
        // over under the lock; URLSession is only called outside it.
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Outcome, Never>) in
                let alreadyCancelled = lock.withLock {
                    continuation = cont
                    return cancelled || Task.isCancelled
                }
                guard !alreadyCancelled else {
                    complete(with: Outcome(bitsPerSecond: nil, bytesReceived: 0))
                    return
                }
                let task = session.dataTask(with: request)
                let cancelledMeanwhile = lock.withLock {
                    if !cancelled { download = task }
                    return cancelled
                }
                if cancelledMeanwhile {
                    task.cancel()
                    complete(with: Outcome(bitsPerSecond: nil, bytesReceived: 0))
                } else {
                    task.resume()
                }
            }
        } onCancel: {
            let task = lock.withLock {
                cancelled = true
                return download
            }
            task?.cancel()
        }
        session.invalidateAndCancel()
        return result
    }

    private func complete(with result: Outcome) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: result)
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let now = Date()
        if start == nil { start = now }
        received += data.count
        let elapsed = now.timeIntervalSince(start ?? now)
        if warmupEnd == nil, elapsed >= warmup {
            warmupEnd = now
            warmupEndBytes = received
        }
        if received >= maxBytes { reachedByteCap = true }
        let done = elapsed >= maxDuration || received >= maxBytes
        lock.unlock()
        if done { dataTask.cancel() }  // -> didCompleteWithError
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let now = Date()
        let steadyBytes = (warmupEnd != nil) ? received - warmupEndBytes : 0
        let steadySeconds = warmupEnd.map { now.timeIntervalSince($0) } ?? 0
        let totalSeconds = start.map { now.timeIntervalSince($0) } ?? 0
        let total = received
        // Our own cancel at the byte cap reports a cancellation error; a body
        // the server finished reports none. Both delivered the whole sample.
        let completed = reachedByteCap || error == nil
        lock.unlock()
        let reading = Self.bitsPerSecond(
            totalBytes: total,
            totalSeconds: totalSeconds,
            steadyBytes: steadyBytes,
            steadySeconds: steadySeconds,
            transferCompleted: completed
        )
        complete(with: Outcome(bitsPerSecond: reading, bytesReceived: total))
    }

    // MARK: Auth — reuse the client's cert-trust policy so self-signed servers work

    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let authDelegate else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        authDelegate.urlSession(session, didReceive: challenge, completionHandler: completionHandler)
    }
}

// MARK: - Jellyfin Client

actor JellyfinClient {
    private var serverURL: URL?
    private var accessToken: String?
    private var userId: String?

    /// What the server at `serverURL` knows this device by; set with it.
    private var deviceId: String
    #if os(tvOS)
    private static let deviceName = "Sashimi tvOS"
    #else
    private static let deviceName = "Sashimi iOS"
    #endif
    private static let clientName = "Sashimi"
    private static let clientVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"

    // Internal so SubtitleManager can use the same certificate trust config
    private(set) var urlSession: URLSession
    /// Shared with the image pipeline so both use one trust policy. When they
    /// disagreed, the API worked on a self-signed server while every image
    /// silently failed.
    let certificateDelegate: CertificateValidationDelegate
    /// Short-budget session for sign-in requests only (#476); see
    /// `SignInNetworking`.
    private var signInSession: URLSession
    /// Session for reachability probes: never waits for connectivity (the
    /// API session does, which turns a dead server into a two-minute hang).
    /// Made on first use; `close()` invalidates it only if it exists.
    private var madeProbeSession: URLSession?
    private var probeSession: URLSession {
        if let madeProbeSession { return madeProbeSession }
        let session = Self.makeProbeSession(delegate: certificateDelegate)
        madeProbeSession = session
        return session
    }
    /// Session for the remote-control WebSocket: the API's certificate trust,
    /// but none of its 120 s resource timeout, which would cut a socket that
    /// is meant to stay open for as long as the app is in front.
    private var madeSocketSession: URLSession?
    private var socketSession: URLSession {
        if let madeSocketSession { return madeSocketSession }
        let session = Self.makeSocketSession(delegate: certificateDelegate)
        madeSocketSession = session
        return session
    }
    /// A URLSession keeps its delegate (and itself) alive until it is
    /// invalidated, so a client that is dropped must be closed or its
    /// sessions leak (#999). After `close()` the client refuses new requests;
    /// requests already running finish first, and the last one out
    /// invalidates the sessions (invalidating under a running request would
    /// race URLSession's task creation, which raises on an invalid session).
    private(set) var isClosed = false
    private var requestsInFlight = 0
    /// Made by `ScopedJellyfinClients`: shared by every caller of one saved
    /// server, so it must never be repointed.
    private let isPinned: Bool
    /// A scoped client's current address, readable without the actor for
    /// the synchronous image URL builders. Nil on the shared client and
    /// other unscoped ones, whose fallback is the active server
    /// (`imageBaseURL`). The lock only guards the URL.
    nonisolated private let scopedImageBase: OSAllocatedUnfairLock<URL?>?
    private let maxRetries = 3
    private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "JellyfinClient")

    static let shared = JellyfinClient()

    /// This install's id: what a server saved without one of its own knows
    /// this device by (`ServerConfig.sentDeviceId`). Kept from the first launch.
    nonisolated static func installDeviceId() -> String {
        if let stored = UserDefaults.standard.string(forKey: "deviceId") {
            return stored
        }
        let newId = UUID().uuidString
        UserDefaults.standard.set(newId, forKey: "deviceId")
        return newId
    }

    private static func makeCertificateDelegate() -> CertificateValidationDelegate {
        // Closures read UserDefaults directly (thread-safe) because challenges
        // arrive on the session's delegate queue, not the main actor.
        CertificateValidationDelegate(
            allowSelfSigned: { host in
                CertificateValidationDelegate.hostAllowance(
                    host: host,
                    listKey: CertificateTrustKeys.selfSignedHosts,
                    legacyKey: CertificateTrustKeys.legacySelfSigned
                )
            },
            allowExpired: { host in
                CertificateValidationDelegate.hostAllowance(
                    host: host,
                    listKey: CertificateTrustKeys.expiredHosts,
                    legacyKey: CertificateTrustKeys.legacyExpired
                )
            },
            isHostTrusted: { host in
                ((UserDefaults.standard.array(forKey: CertificateTrustKeys.trustedHosts) as? [String]) ?? []).contains(host)
            },
            hasException: { host in CertificatePins.hasException(host) },
            pinnedFingerprint: { host in CertificatePins.pin(for: host) },
            replacePin: { host, expected, fingerprint in CertificatePins.replace(expected, with: fingerprint, for: host) }
        )
    }

    private static func makeURLSession(
        delegate: CertificateValidationDelegate
    ) -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.waitsForConnectivity = true
        config.urlCache = nil  // Disable caching to ensure fresh API responses
        config.protocolClasses = testURLProtocolClasses + (config.protocolClasses ?? [])
        return URLSession(
            configuration: config,
            delegate: delegate,
            delegateQueue: nil
        )
    }

    /// Tests only: URLProtocol classes put in front of every client created
    /// afterwards, so a test can answer requests without a server. The
    /// bandwidth and reachability probes use them too, so activating a server
    /// in a test never reaches the network (#874).
    nonisolated(unsafe) static var testURLProtocolClasses: [AnyClass] = []

    #if DEBUG
    /// Tests only: `shared` is made at launch, before a test can set
    /// `testURLProtocolClasses`; this makes it use them.
    func remakeSessionsForTesting() {
        urlSession = Self.makeURLSession(delegate: certificateDelegate)
        signInSession = SignInNetworking.makeSession()
    }
    #endif

    private static func makeSocketSession(delegate: CertificateValidationDelegate) -> URLSession {
        let config = URLSessionConfiguration.default
        // Idle limit between frames; the keep-alive runs every 30 s.
        config.timeoutIntervalForRequest = 90
        config.waitsForConnectivity = false
        config.urlCache = nil
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    private static func makeProbeSession(delegate: CertificateValidationDelegate) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = ServerReachabilityTracker.probeTimeout
        config.timeoutIntervalForResource = ServerReachabilityTracker.probeTimeout + 1
        config.waitsForConnectivity = false
        config.urlCache = nil
        config.protocolClasses = testURLProtocolClasses + (config.protocolClasses ?? [])
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    /// A client for no server, already closed: every request fails at
    /// once. For a caller that must hold a client for a server that is gone;
    /// a plain `JellyfinClient()` would leave its URLSessions behind (#999).
    static func unavailable() -> JellyfinClient {
        let client = JellyfinClient()
        Task { await client.close() }
        return client
    }

    private init(
        scopedServerURL: URL?,
        accessToken: String?,
        userId: String?,
        deviceId: String,
        pinned: Bool = false,
        bandwidthStore: BandwidthMeasurementStore = .shared
    ) {
        self.deviceId = deviceId
        self.serverURL = scopedServerURL
        self.accessToken = accessToken
        self.userId = userId
        self.bandwidthStore = bandwidthStore
        self.isPinned = pinned
        self.scopedImageBase = scopedServerURL.map { OSAllocatedUnfairLock(initialState: $0) }
        let delegate = Self.makeCertificateDelegate()
        self.certificateDelegate = delegate
        self.urlSession = Self.makeURLSession(delegate: delegate)
        self.signInSession = SignInNetworking.makeSession()
    }

    init() {
        self.init(scopedServerURL: nil, accessToken: nil, userId: nil, deviceId: Self.installDeviceId())
    }

    /// Creates an immutable-in-practice client for one saved server. Unlike
    /// `shared.configure`, this instance can never be repointed by another
    /// route while a playback session is awaiting a report.
    init(
        serverURL: URL,
        accessToken: String,
        userId: String,
        deviceId: String,
        bandwidthStore: BandwidthMeasurementStore = .shared
    ) {
        self.init(
            scopedServerURL: serverURL,
            accessToken: accessToken,
            userId: userId,
            deviceId: deviceId,
            bandwidthStore: bandwidthStore
        )
    }

    /// The client `ScopedJellyfinClients` shares for one saved server: like
    /// the scoped init, and it refuses to be repointed.
    static func pinned(serverURL: URL, accessToken: String, userId: String, deviceId: String) -> JellyfinClient {
        JellyfinClient(scopedServerURL: serverURL, accessToken: accessToken, userId: userId, deviceId: deviceId, pinned: true)
    }

    /// Only while the client is still on `refused`. Returns whether it cleared.
    func clearCredentials(ifOn refused: String?) -> Bool {
        guard accessToken == refused, !refusesRepoint() else { return false }
        clearCredentials()
        return true
    }

    func clearCredentials() {
        guard !refusesRepoint() else { return }
        scopedImageBase?.withLock { $0 = nil }
        self.serverURL = nil
        self.accessToken = nil
        self.userId = nil
    }

    func configure(serverURL: URL, accessToken: String? = nil, userId: String? = nil, deviceId: String) {
        guard !refusesRepoint() else { return }
        scopedImageBase?.withLock { $0 = serverURL }
        self.serverURL = serverURL
        self.accessToken = accessToken
        self.userId = userId
        self.deviceId = deviceId
        // Bandwidth state is keyed by server URL in `bandwidthStore`, so there
        // is nothing to reset here: a new server has its own entry, and
        // repointing at the same server (a server-scoped route ending)
        // keeps its measurement. This used to wipe the
        // measurement on every configure, same server or not, and nothing
        // re-probed afterwards (#631).
    }

    /// A pinned client is shared by every caller of its server
    /// (`ScopedJellyfinClients`): repointing it would send one caller's
    /// requests to another server, so it refuses.
    private func refusesRepoint() -> Bool {
        guard isPinned else { return false }
        logger.fault("Refused to repoint a client scoped to one saved server")
        return true
    }

    /// Ends this client: no new requests, and its URLSessions are
    /// invalidated once the requests already running have finished.
    /// Call it for a client that is being dropped (its server was removed
    /// or signed out, or a one-off client is done). Never on `shared`.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        if requestsInFlight == 0 { invalidateSessions() }
    }

    private func invalidateSessions() {
        urlSession.invalidateAndCancel()
        signInSession.invalidateAndCancel()
        madeProbeSession?.invalidateAndCancel()
        madeSocketSession?.invalidateAndCancel()
    }

    /// Brackets every use of this client's sessions (see `isClosed`).
    private func beginRequest() throws {
        guard !isClosed else { throw JellyfinError.notConfigured }
        requestsInFlight += 1
    }

    private func endRequest() {
        requestsInFlight -= 1
        if isClosed, requestsInFlight == 0 { invalidateSessions() }
    }

    /// Where this device's bandwidth to each server is recorded. Shared by
    /// every client instance: the player talks to the server through its own
    /// per-server client, and it must see the probe the session started (#631).
    private let bandwidthStore: BandwidthMeasurementStore

    /// This client's server's bandwidth, kept as every server kind keeps it.
    private var bandwidth: ServerBandwidth {
        ServerBandwidth(
            store: bandwidthStore, serverURL: serverURL, isLocalServer: PlaybackSelection.isLocalServer(serverURL)
        )
    }

    #if DEBUG
    /// Records a measurement for this client's server, visible to every client
    /// of that server. The probe records through the store directly, because
    /// it may outlive a repoint of this client; this is the seam for tests.
    func recordBandwidthMeasurement(bitsPerSecond: Int) {
        guard let serverURL else { return }
        bandwidthStore.record(bitsPerSecond: bitsPerSecond, for: serverURL)
    }
    #endif

    /// Kicks a background re-probe when the measurement is stale
    /// (`ServerBandwidth.maxAge`). Called on the Auto path at playback time;
    /// deliberately non-blocking.
    private func refreshBandwidthIfStale() {
        guard bandwidth.isStale else { return }
        logger.info("Bandwidth measurement stale (>1h); re-probing in background")
        startBandwidthMeasurement()
    }

    /// Where the Auto bitrate cap currently comes from. Read by Settings and
    /// logged with every PlaybackInfo request: a cap in force used to be
    /// invisible, so an unexplained transcode sent debugging to the server.
    struct BandwidthStatus: Equatable, Sendable {
        /// nil until a probe succeeds — the cap is a default until then.
        let measuredBitrate: Int?
        let cap: Int
        let isLocalServer: Bool
        /// Whether the active link is wired Ethernet. Wireless links get a
        /// smooth-4K ceiling so a heavy source is never copied over Wi-Fi.
        let isWired: Bool
        /// The probe was skipped because the link costs the viewer data.
        var skippedOnMeteredNetwork = false
        /// The lowest recent rate playback itself downloaded at over this
        /// kind of link (wired or not). Raises the wireless ceiling once known.
        var sustainedBitrate: Int?

        var isMeasured: Bool { measuredBitrate != nil }

        /// Where the cap came from, for diagnostics and Settings.
        var capSource: String {
            if isMeasured { return "measured" }
            return skippedOnMeteredNetwork ? "default-metered" : "default"
        }
    }

    var bandwidthStatus: BandwidthStatus {
        bandwidth.status
    }

    /// Remembers what playback actually downloaded at from this server over
    /// the current kind of link (an access-log reading).
    func recordSustainedThroughput(bitsPerSecond: Double, bytesTransferred: Int64) {
        bandwidth.recordSustained(bitsPerSecond: bitsPerSecond, bytesTransferred: bytesTransferred)
    }

    /// The bitrate to request on "Auto" (`ServerBandwidth.autoBitrateCap`).
    private func autoBitrateCap() -> Int {
        bandwidth.autoBitrateCap
    }

    /// Starts measuring the connection by timing the BitrateTest route,
    /// retrying with backoff until a probe succeeds (`ServerBandwidth`).
    /// Returns immediately; the Auto cap updates when one lands.
    func startBandwidthMeasurement() {
        // Captured now: the shared client can be repointed while the probe
        // runs, and the probe must keep talking to the server it measures.
        let authorization = authorizationHeader
        let trust = certificateDelegate
        bandwidth.startMeasuring(logger: logger) { serverURL in
            await Self.timeBitrateTest(serverURL: serverURL, authorization: authorization, trust: trust)
        }
    }

    /// Starts a probe only when this server has none, or its last round
    /// failed some minutes ago (`ServerBandwidth.isRoundDue`).
    func startBandwidthMeasurementIfDue() {
        guard bandwidth.isRoundDue else { return }
        startBandwidthMeasurement()
    }

    /// `ServerBandwidth.waitForMeasurement`: remote servers only.
    func waitForBandwidthMeasurement(upTo timeout: Duration) async {
        await bandwidth.waitForMeasurement(upTo: timeout)
    }

    /// `ServerBandwidth.waitForAnyMeasurement`.
    func waitForAnyBandwidthMeasurement(upTo timeout: Duration) async {
        await bandwidth.waitForAnyMeasurement(upTo: timeout)
    }

    /// One timed download from the server's BitrateTest endpoint.
    private static func timeBitrateTest(
        serverURL: URL, authorization: String, trust: CertificateValidationDelegate
    ) async -> SustainedBandwidthProbe.Outcome {
        // Request far more than we'll read: the probe streams the response and
        // stops at whichever of its byte/duration caps comes first, so this is
        // only an upper bound that fast links hit and slow links never reach.
        guard var components = URLComponents(
            url: serverURL.appendingPathComponent("Playback/BitrateTest"),
            resolvingAgainstBaseURL: false
        ) else { return SustainedBandwidthProbe.Outcome(bitsPerSecond: nil, bytesReceived: 0) }
        components.queryItems = [URLQueryItem(name: "Size", value: "50000000")]
        guard let url = components.url else { return SustainedBandwidthProbe.Outcome(bitsPerSecond: nil, bytesReceived: 0) }

        var req = URLRequest(url: url)
        req.setValue(authorization, forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 20
        return await SustainedBandwidthProbe(authDelegate: trust).run(request: req)
    }

    var isConfigured: Bool {
        serverURL != nil && accessToken != nil && userId != nil
    }

    var currentUserId: String? {
        userId
    }

    var currentServerURL: URL? {
        serverURL
    }

    private var authorizationHeader: String {
        Self.authorizationHeader(token: accessToken, deviceId: deviceId)
    }

    /// The one `Authorization: MediaBrowser …` value every request carries.
    /// Static so a request built without a client (`subtitleRequest`) sends
    /// exactly the same header. Jellyfin 12 accepts only this form on
    /// authorized routes; the legacy `X-Emby-Token` header gets 401.
    nonisolated static func authorizationHeader(token: String?, deviceId: String) -> String {
        var parts = [
            "MediaBrowser Client=\"\(clientName)\"",
            "Device=\"\(deviceName)\"",
            "DeviceId=\"\(deviceId)\"",
            "Version=\"\(clientVersion)\""
        ]
        if let token {
            parts.append("Token=\"\(token)\"")
        }
        return parts.joined(separator: ", ")
    }

    /// `percentEncodedQueryItems` are used as given (no second encoding) and replace `queryItems`.
    private static func requestURL(
        base: URL, path: String, queryItems: [URLQueryItem]?, percentEncodedQueryItems: [URLQueryItem]?
    ) throws -> URL {
        guard var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw JellyfinError.invalidURL
        }
        components.queryItems = queryItems
        components.encodePlusSigns()
        if let percentEncodedQueryItems {
            components.percentEncodedQueryItems = percentEncodedQueryItems
        }
        guard let url = components.url else {
            throw JellyfinError.invalidURL
        }
        return url
    }

    /// False for requests made on behalf of something kept to Wi-Fi: a
    /// download's playback info, with "Download over Cellular" off.
    @TaskLocal static var allowsMeteredNetwork = true

    private func apiRequest(url: URL, method: String, body: Data?) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        if !Self.allowsMeteredNetwork {
            request.allowsCellularAccess = false
            request.allowsExpensiveNetworkAccess = false
            request.allowsConstrainedNetworkAccess = false
        }
        return request
    }

    private func request(
        path: String,
        method: String = "GET",
        queryItems: [URLQueryItem]? = nil,
        percentEncodedQueryItems: [URLQueryItem]? = nil,
        body: Data? = nil,
        isAuthRequest: Bool = false,
        isSignInStep: Bool = false,
        surfacesProblemDetails: Bool = false,
        retryCount: Int = 0
    ) async throws -> Data {
        guard let serverURL else {
            throw JellyfinError.notConfigured
        }

        let url = try Self.requestURL(
            base: serverURL, path: path, queryItems: queryItems, percentEncodedQueryItems: percentEncodedQueryItems)
        let request = apiRequest(url: url, method: method, body: body)
        // This client may be given another token before the answer is in.
        let sentToken = accessToken

        // Only idempotent requests are safe to retry: a timed-out-but-delivered
        // POST (e.g. reportPlaybackStopped) would otherwise be applied twice.
        // GET and DELETE are idempotent per HTTP semantics (repeating a
        // DELETE, e.g. unmark-favorite, converges to the same state).
        // Sign-in steps are never retried: the user is watching a spinner, and
        // retrying an unreachable server multiplied the wait (#476).
        let isRetryable = (method == "GET" || method == "DELETE") && !isSignInStep

        do {
            let (data, response) = try await send(request, isSignInStep: isSignInStep)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw JellyfinError.invalidResponse
            }

            // At sign-in a 401 is a wrong password (or Quick Connect turned
            // off) and a 403 an account the server doesn't let in (#1134).
            // For normal requests, only 401 proves that the token is no
            // longer valid. A 403 is a permission response and must not delete
            // a healthy saved session from a read-only Jellyfin account.
            if isAuthRequest && httpResponse.statusCode == 401 { throw JellyfinError.invalidCredentials }
            if isAuthRequest && httpResponse.statusCode == 403 { throw JellyfinError.signInNotAllowed }
            if httpResponse.statusCode == 401 {
                await SessionManager.shared.serverRefused(token: sentToken, serverURL: serverURL)
                throw JellyfinError.sessionExpired
            }

            // A gateway error is a proxy saying Jellyfin is gone; let the
            // network monitor probe while this request retries.
            noteFailureIfUnreachable(statusCode: httpResponse.statusCode)

            // Retry on 5xx server errors
            if (500...599).contains(httpResponse.statusCode) && isRetryable && retryCount < maxRetries {
                let delay = pow(2.0, Double(retryCount))
                try await Task.sleep(for: .seconds(delay))
                return try await self.request(path: path, method: method, queryItems: queryItems, percentEncodedQueryItems: percentEncodedQueryItems, body: body, isAuthRequest: isAuthRequest, surfacesProblemDetails: surfacesProblemDetails, retryCount: retryCount + 1)
            }

            // A retried DELETE whose first attempt was applied but whose
            // answer was lost (a timeout, a dropped link) finds nothing left
            // to delete. That 404 is the state the caller asked for, not
            // "Content not found" for something it just removed (#999). The
            // first attempt got no 404, so the route itself exists.
            if method == "DELETE", retryCount > 0, httpResponse.statusCode == 404 {
                return Data()
            }

            guard (200...299).contains(httpResponse.statusCode) else {
                if surfacesProblemDetails, let message = ProblemDetails.message(in: data) {
                    throw JellyfinError.serverMessage(statusCode: httpResponse.statusCode, message: message)
                }
                throw JellyfinError.httpError(statusCode: httpResponse.statusCode)
            }

            return data
        } catch let error as JellyfinError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Probe in parallel with the retries below: they can take a
            // minute against a dead server, the probe a few seconds.
            noteFailureIfUnreachable(error)
            // Retry on network errors (URLError)
            if isRetryable && retryCount < maxRetries {
                let delay = pow(2.0, Double(retryCount))
                try await Task.sleep(for: .seconds(delay))
                return try await self.request(path: path, method: method, queryItems: queryItems, percentEncodedQueryItems: percentEncodedQueryItems, body: body, isAuthRequest: isAuthRequest, surfacesProblemDetails: surfacesProblemDetails, retryCount: retryCount + 1)
            }
            throw JellyfinError.networkError(error)
        }
    }

    /// Like `request`, but the statuses in `allowing` come back with their
    /// body instead of throwing. For calls that carry a secret: it never
    /// retries and never logs the body. A 401 still means the Jellyfin
    /// session expired.
    private func requestReturningStatus(
        path: String,
        method: String,
        body: Data? = nil,
        allowing: Set<Int>,
        allowingServerErrors: Bool = false
    ) async throws -> (status: Int, data: Data) {
        guard let serverURL else { throw JellyfinError.notConfigured }
        guard let url = URLComponents(
            url: serverURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)?.url
        else { throw JellyfinError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        let sentToken = accessToken

        do {
            let (data, response) = try await send(request, isSignInStep: false)
            guard let http = response as? HTTPURLResponse else { throw JellyfinError.invalidResponse }
            if http.statusCode == 401 {
                await SessionManager.shared.serverRefused(token: sentToken, serverURL: serverURL)
                throw JellyfinError.sessionExpired
            }
            // A 5xx the caller handles is the route's own answer, not Jellyfin being down.
            let handled = allowingServerErrors && (500...599).contains(http.statusCode)
            if !handled { noteFailureIfUnreachable(statusCode: http.statusCode) }
            guard (200...299).contains(http.statusCode) || allowing.contains(http.statusCode) || handled else {
                throw JellyfinError.httpError(statusCode: http.statusCode)
            }
            return (http.statusCode, data)
        } catch let error as JellyfinError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            noteFailureIfUnreachable(error)
            throw JellyfinError.networkError(error)
        }
    }

    private func send(_ request: URLRequest, isSignInStep: Bool) async throws -> (Data, URLResponse) {
        try beginRequest()
        defer { endRequest() }
        guard isSignInStep else {
            do {
                return try await urlSession.data(for: request)
            } catch {
                throw translateTrustRejection(error, for: request)
            }
        }
        return try await SignInNetworking.data(
            for: request,
            session: signInSession,
            trustPolicy: certificateDelegate
        )
    }

    /// The trust delegate refusing a certificate makes URLSession report
    /// `.cancelled`, which nothing could tell from a cancelled task; when the
    /// delegate refused this host and the task wasn't cancelled, it is the
    /// certificate failure it really was (`TransportFailure`).
    private func translateTrustRejection(_ error: Error, for request: URLRequest) -> Error {
        guard let urlError = error as? URLError, urlError.code == .cancelled, !Task.isCancelled,
              let host = request.url?.host, certificateDelegate.rejectedServerTrust(for: host) else { return error }
        return URLError(.serverCertificateUntrusted)
    }

    /// Ends this client's session on the server (`POST /Sessions/Logout`), so
    /// the access token stops working there and the device leaves the
    /// server's Devices list. Best effort with a short timeout: sign-out never
    /// waits on an unreachable server. Bypasses `request` on purpose: its 401
    /// handling would sign out whatever server is active, and a token that is
    /// already dead needs nothing more.
    @discardableResult
    func revokeSession(timeout: TimeInterval = 5) async -> Bool {
        guard let serverURL, accessToken != nil,
              let url = try? Self.requestURL(base: serverURL, path: "/Sessions/Logout",
                                             queryItems: nil, percentEncodedQueryItems: nil) else { return false }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        guard (try? beginRequest()) != nil else { return false }
        defer { endRequest() }
        guard let (_, response) = try? await urlSession.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return (200...299).contains(status)
    }

    func authenticate(username: String, password: String) async throws -> AuthenticationResult {
        let body = ["Username": username, "Pw": password]
        let bodyData = try JSONEncoder().encode(body)

        let data = try await request(
            path: "/Users/AuthenticateByName",
            method: "POST",
            body: bodyData,
            isAuthRequest: true,
            isSignInStep: true
        )

        let result = try JSONDecoder().decode(AuthenticationResult.self, from: data)
        self.accessToken = result.accessToken
        self.userId = result.user.id

        return result
    }

    // MARK: - Quick Connect

    // Every Quick Connect call is a sign-in step (short budget, never retried)
    // and an auth request, so a 401 from a server with Quick Connect turned
    // off reads as `invalidCredentials` instead of expiring a live session.

    /// Whether the server accepts Quick Connect sign-ins. Any failure reads as
    /// "no": the button is an extra and never blocks password sign-in.
    func isQuickConnectEnabled() async -> Bool {
        await quickConnectAvailability() == .enabled
    }

    /// Quick Connect's state, telling a server that answered "off" from one
    /// that couldn't be asked. A rejected certificate used to hide the button
    /// silently, as if the server had it turned off (#999).
    func quickConnectAvailability() async -> QuickConnectAvailability {
        do {
            let data = try await request(
                path: "/QuickConnect/Enabled",
                isAuthRequest: true,
                isSignInStep: true
            )
            return ((try? JSONDecoder().decode(Bool.self, from: data)) ?? false) ? .enabled : .disabled
        } catch JellyfinError.networkError(let underlying) {
            // Sign-in's own wording: the login form is where this shows.
            let message = SignInFailure.message(for: underlying) ?? TransportFailure.classify(underlying).message
            return .unreachable(message: message)
        } catch {
            // The server answered (401, 404, no route): it's off.
            return .disabled
        }
    }

    /// Starts a request; the result carries the code to show and the secret
    /// to poll with. Jellyfin 10.8 has only GET for this and newer servers
    /// are dropping it, so a 405 to the POST is asked again once with GET.
    func initiateQuickConnect() async throws -> QuickConnectResult {
        func initiate(_ method: String) async throws -> Data {
            try await request(path: "/QuickConnect/Initiate", method: method, isAuthRequest: true, isSignInStep: true)
        }
        let data: Data
        do {
            data = try await initiate("POST")
        } catch JellyfinError.httpError(statusCode: 405) {
            data = try await initiate("GET")
        }
        return try JSONDecoder().decode(QuickConnectResult.self, from: data)
    }

    /// The request's current state. The server answers 404 once it has
    /// expired the request (10 minutes after it started).
    func quickConnectState(secret: String) async throws -> QuickConnectResult {
        let data = try await request(
            path: "/QuickConnect/Connect",
            queryItems: [URLQueryItem(name: "secret", value: secret)],
            isAuthRequest: true,
            isSignInStep: true
        )
        return try JSONDecoder().decode(QuickConnectResult.self, from: data)
    }

    /// Trades an approved request's secret for a session: the same
    /// `AuthenticationResult` a password sign-in returns.
    func authenticateWithQuickConnect(secret: String) async throws -> AuthenticationResult {
        let bodyData = try JSONEncoder().encode(["Secret": secret])

        let data = try await request(
            path: "/Users/AuthenticateWithQuickConnect",
            method: "POST",
            body: bodyData,
            isAuthRequest: true,
            isSignInStep: true
        )

        let result = try JSONDecoder().decode(AuthenticationResult.self, from: data)
        self.accessToken = result.accessToken
        self.userId = result.user.id

        return result
    }

    /// Approves the request another device (a TV) is showing `code` for,
    /// signing that device in as this client's user. Sent with this client's
    /// own token. As an auth request, a 401 (Quick Connect switched off)
    /// surfaces as `invalidCredentials` rather than ending this session; an
    /// unknown or expired code is a 404.
    func authorizeQuickConnect(code: String) async throws -> Bool {
        let data = try await request(
            path: "/QuickConnect/Authorize",
            method: "POST",
            queryItems: [URLQueryItem(name: "code", value: code)],
            isAuthRequest: true
        )
        return (try? JSONDecoder().decode(Bool.self, from: data)) ?? false
    }

    func getResumeItems(limit: Int = 20) async throws -> [BaseItemDto] {
        guard let userId else { throw JellyfinError.notConfigured }

        let data = try await request(
            path: "/Users/\(userId)/Items/Resume",
            queryItems: [
                URLQueryItem(name: "Limit", value: "\(limit)"),
                // Without this the server also returns Seasons and Series whose
                // children are partly watched — folders with a PlayedPercentage
                // but no playback position — and they land in Continue
                // Watching as cards that cannot be resumed. Verified against
                // the live server: unfiltered, 5 Seasons and a Series came back
                // among the episodes; with MediaTypes=Video, episodes only.
                URLQueryItem(name: "MediaTypes", value: "Video"),
                URLQueryItem(name: "Fields", value: "Overview,PrimaryImageAspectRatio,CommunityRating,OfficialRating,Genres,Taglines,ParentBackdropImageTags,UserData,Path,MediaStreams"),
                URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Thumb"),
                URLQueryItem(name: "Recursive", value: "true")
            ]
        )

        let response = try JSONDecoder().decode(ItemsResponse.self, from: data)
        return response.items
    }

    /// The Continue Watching row ranked by the server's Continue Watching plugin
    /// (bitstorm-labs/jellyfin-plugin-continue-watching), or nil when the server
    /// doesn't have it (404) — the caller then builds the row itself.
    func getContinueWatching(limit: Int = 20) async throws -> [BaseItemDto]? {
        guard let userId else { throw JellyfinError.notConfigured }

        do {
            let data = try await request(
                path: "/ContinueWatching",
                queryItems: [
                    URLQueryItem(name: "userId", value: userId),
                    URLQueryItem(name: "limit", value: "\(limit)"),
                    URLQueryItem(name: "fields", value: "Overview,PrimaryImageAspectRatio,CommunityRating,OfficialRating,Genres,Taglines,ParentBackdropImageTags,UserData,Path,MediaStreams"),
                    URLQueryItem(name: "enableImageTypes", value: "Primary,Backdrop,Thumb")
                ]
            )
            return try JSONDecoder().decode(ItemsResponse.self, from: data).items
        } catch JellyfinError.httpError(statusCode: 404) {
            return nil
        }
    }

    /// Most recently finished episodes, newest first. Continue Watching dates
    /// an unstarted Next Up episode by its series' latest one: Jellyfin gives
    /// neither the episode nor the Series item a LastPlayedDate.
    func getRecentlyPlayedEpisodes(limit: Int = 100) async throws -> [BaseItemDto] {
        guard let userId else { throw JellyfinError.notConfigured }

        let data = try await request(
            path: "/Users/\(userId)/Items",
            queryItems: [
                URLQueryItem(name: "Recursive", value: "true"),
                URLQueryItem(name: "IncludeItemTypes", value: "Episode"),
                URLQueryItem(name: "Filters", value: "IsPlayed"),
                URLQueryItem(name: "SortBy", value: "DatePlayed"),
                URLQueryItem(name: "SortOrder", value: "Descending"),
                URLQueryItem(name: "Limit", value: "\(limit)"),
                URLQueryItem(name: "EnableUserData", value: "true"),
                URLQueryItem(name: "EnableImages", value: "false")
            ]
        )

        return try JSONDecoder().decode(ItemsResponse.self, from: data).items
    }

    /// Next-up episodes. Pass `seriesId` to ask the server for the next
    /// episode of one specific series (used to resolve a Series handed to a
    /// play action into the episode that should actually play).
    func getNextUp(seriesId: String? = nil, limit: Int = 50) async throws -> [BaseItemDto] {
        guard let userId else { throw JellyfinError.notConfigured }

        var queryItems = [
            URLQueryItem(name: "UserId", value: userId),
            URLQueryItem(name: "Limit", value: "\(limit)"),
            URLQueryItem(name: "Fields", value: "Overview,PrimaryImageAspectRatio,CommunityRating,OfficialRating,Genres,Taglines,UserData,ParentBackdropImageTags,Path,MediaStreams"),
            URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Thumb"),
            URLQueryItem(name: "EnableRewatching", value: "false"),
            URLQueryItem(name: "DisableFirstEpisode", value: "false")
        ]
        if let seriesId {
            queryItems.append(URLQueryItem(name: "SeriesId", value: seriesId))
        }

        let data = try await request(
            path: "/Shows/NextUp",
            queryItems: queryItems
        )

        let response = try JSONDecoder().decode(ItemsResponse.self, from: data)
        // Jellyfin's Next Up hands a never-started show a special (Ted Lasso
        // S0E9, Battlestar Galactica S0E1 on a real server). Specials come
        // after the regular seasons, so swap one for the first unwatched
        // regular episode while there is one.
        var items = response.items
        let swaps: [(index: Int, seriesId: String)] = items.indices.compactMap { index in
            guard items[index].isSpecial, let seriesId = items[index].seriesId else { return nil }
            return (index: index, seriesId: seriesId)
        }
        // Each swap is two or three requests. One after another they held
        // the Home Next Up row for a new user with several never-started
        // shows; a few at a time keeps it to about one swap's wait.
        for (index, regular) in await regularEpisodes(for: swaps) {
            items[index] = regular
        }
        return items
    }

    /// The most special-episode swaps `getNextUp` runs at once.
    static let nextUpSwapConcurrency = 4

    /// The first unwatched regular episode for each (row index, series),
    /// fetched `nextUpSwapConcurrency` at a time. A series with none, or a
    /// failed lookup, is left out: its row keeps the special.
    private func regularEpisodes(for swaps: [(index: Int, seriesId: String)]) async -> [(Int, BaseItemDto)] {
        guard !swaps.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, BaseItemDto?).self, returning: [(Int, BaseItemDto)].self) { group in
            var next = 0
            var found: [(Int, BaseItemDto)] = []
            while next < min(Self.nextUpSwapConcurrency, swaps.count) {
                let swap = swaps[next]
                group.addTask { (swap.index, try? await self.firstRegularEpisode(seriesId: swap.seriesId, unplayedOnly: true)) }
                next += 1
            }
            for await (index, regular) in group {
                if let regular { found.append((index, regular)) }
                if next < swaps.count {
                    let swap = swaps[next]
                    group.addTask { (swap.index, try? await self.firstRegularEpisode(seriesId: swap.seriesId, unplayedOnly: true)) }
                    next += 1
                }
            }
            return found
        }
    }

    /// The first regular (non-special) episode of a series, optionally the
    /// first unwatched one. Sorted by season, Season 0 comes first, so this
    /// steps past however many specials there are.
    func firstRegularEpisode(seriesId: String, unplayedOnly: Bool) async throws -> BaseItemDto? {
        // swiftlint:disable:next discouraged_optional_boolean
        let isPlayed: Bool? = unplayedOnly ? false : nil
        var specials = 0
        if let season = try await getSeasons(seriesId: seriesId).first(where: { $0.indexNumber == 0 }) {
            specials = try await getItems(
                parentId: season.id, includeTypes: [.episode], limit: 1, isPlayed: isPlayed
            ).totalRecordCount
        }
        return try await getItems(
            parentId: seriesId,
            includeTypes: [.episode],
            sortBy: "ParentIndexNumber,IndexNumber",
            limit: 1,
            startIndex: specials,
            isPlayed: isPlayed
        ).items.first
    }

    func getLatestMedia(parentId: String? = nil, limit: Int = 16, includeWatched: Bool = false, collectionType: String? = nil, groupItems: Bool = true) async throws -> [BaseItemDto] {
        guard let userId else { throw JellyfinError.notConfigured }

        if includeWatched {
            // Determine item types based on collection type
            let itemTypes: String
            if let collectionType = collectionType?.lowercased() {
                switch collectionType {
                case "tvshows":
                    // Series (YouTube channels are series too) sorted by when
                    // content was last added. YouTube used to fetch Episodes and
                    // let the caller dedupe them down to channels — but a channel
                    // that uploads a burst then fills the whole limit, and the row
                    // collapses to one or two avatars until the next channel posts.
                    itemTypes = "Series"
                case "movies":
                    itemTypes = "Movie"
                default:
                    itemTypes = "Movie,Series,Episode"
                }
            } else {
                itemTypes = "Movie,Series,Episode"
            }

            // Use /Items endpoint with date sorting to include watched items
            // For TV series, sort by DateLastContentAdded to show series with newest episodes first
            let isTVSeries = collectionType?.lowercased() == "tvshows"
            let sortBy = isTVSeries ? "DateLastContentAdded,SortName" : "DateCreated,SortName"

            var queryItems = [
                URLQueryItem(name: "Limit", value: "\(limit)"),
                URLQueryItem(name: "Fields", value: "Overview,PrimaryImageAspectRatio,CommunityRating,OfficialRating,Genres,Taglines,MediaStreams"),
                URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Thumb"),
                URLQueryItem(name: "SortBy", value: sortBy),
                URLQueryItem(name: "SortOrder", value: "Descending"),
                URLQueryItem(name: "Recursive", value: "true"),
                URLQueryItem(name: "IncludeItemTypes", value: itemTypes)
            ]

            if let parentId {
                queryItems.append(URLQueryItem(name: "ParentId", value: parentId))
            }

            let data = try await request(
                path: "/Users/\(userId)/Items",
                queryItems: queryItems
            )

            let response = try JSONDecoder().decode(ItemsResponse.self, from: data)
            return response.items
        } else {
            // Use /Items/Latest which filters out watched by default
            var queryItems = [
                URLQueryItem(name: "Limit", value: "\(limit)"),
                URLQueryItem(name: "Fields", value: "Overview,PrimaryImageAspectRatio,CommunityRating,OfficialRating,Genres,Taglines,MediaStreams"),
                URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Thumb")
            ]

            // Grouping is ON by default (the Recently Added row wants it: a
            // channel's burst of new videos should be one card, not five). The
            // hero passes false — grouped, a channel that posted several videos
            // collapses into its Series and the hero shows the CHANNEL rather
            // than a video. Verified against the server: grouped returns a
            // Series/Episode mix, ungrouped returns 10/10 Episodes.
            if !groupItems {
                queryItems.append(URLQueryItem(name: "GroupItems", value: "false"))
            }

            if let parentId {
                queryItems.append(URLQueryItem(name: "ParentId", value: parentId))
            }

            let data = try await request(
                path: "/Users/\(userId)/Items/Latest",
                queryItems: queryItems
            )

            return try JSONDecoder().decode([BaseItemDto].self, from: data)
        }
    }

    func getLibraryViews() async throws -> [JellyfinLibrary] {
        guard let userId else { throw JellyfinError.notConfigured }

        let data = try await request(path: "/Users/\(userId)/Views")
        let response = try JSONDecoder().decode(LibraryViewsResponse.self, from: data)
        return response.items.filter(\.isListed)
    }

    /// What a grid of posters needs.
    /// SortName: the library A-Z jump matches letters against it.
    private static let gridFields = "Overview,PrimaryImageAspectRatio,CommunityRating,OfficialRating,Genres,Taglines,"
        + "ProductionYear,PremiereDate,UserData,ImageTags,Path,LibraryName,MediaStreams,SortName"

    /// Neither `Recursive` nor `IncludeItemTypes`: with either one the server
    /// answers with everything below, a show's every episode included. Without
    /// a `sort` no `SortBy` either: a collection has its own order, by date or
    /// by name (Jellyfin 12.4, checked on a test server for #1160).
    func getContents(of containerId: String, sort: ContentsSort?, limit: Int, startIndex: Int) async throws -> ItemsResponse {
        guard let userId else { throw JellyfinError.notConfigured }
        let data = try await request(path: "/Users/\(userId)/Items", queryItems: [
            URLQueryItem(name: "ParentId", value: containerId),
            URLQueryItem(name: "ExcludeItemTypes", value: "Photo"),
            URLQueryItem(name: "Fields", value: Self.gridFields),
            URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Thumb"),
            URLQueryItem(name: "Limit", value: "\(limit)"),
            URLQueryItem(name: "StartIndex", value: "\(startIndex)")
        ] + (sort.map { [URLQueryItem(name: "SortBy", value: $0.by), URLQueryItem(name: "SortOrder", value: $0.order)] } ?? []))
        return try JSONDecoder().decode(ItemsResponse.self, from: data)
    }

    func getItems(
        parentId: String? = nil,
        includeTypes: [ItemType]? = nil,
        sortBy: String = "SortName",
        sortOrder: String = "Ascending",
        limit: Int = 100,
        startIndex: Int = 0,
        // swiftlint:disable:next discouraged_optional_boolean
        isPlayed: Bool? = nil,
        // swiftlint:disable:next discouraged_optional_boolean
        isFavorite: Bool? = nil,
        // swiftlint:disable:next discouraged_optional_boolean
        isResumable: Bool? = nil,
        personId: String? = nil,
        searchTerm: String? = nil
    ) async throws -> ItemsResponse {
        guard let userId else { throw JellyfinError.notConfigured }

        var queryItems = [
            URLQueryItem(name: "SortBy", value: sortBy),
            URLQueryItem(name: "SortOrder", value: sortOrder),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "Fields", value: Self.gridFields),
            URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Thumb"),
            URLQueryItem(name: "Limit", value: "\(limit)"),
            URLQueryItem(name: "StartIndex", value: "\(startIndex)")
        ]

        if let parentId {
            queryItems.append(URLQueryItem(name: "ParentId", value: parentId))
        }

        if let personId {
            queryItems.append(URLQueryItem(name: "PersonIds", value: personId))
        }

        if let searchTerm {
            queryItems.append(URLQueryItem(name: "SearchTerm", value: searchTerm))
        }

        if let types = includeTypes {
            queryItems.append(URLQueryItem(name: "IncludeItemTypes", value: types.map(\.rawValue).joined(separator: ",")))
        }

        if let isPlayed {
            queryItems.append(URLQueryItem(name: "IsPlayed", value: isPlayed ? "true" : "false"))
        }

        if let isFavorite, isFavorite {
            queryItems.append(URLQueryItem(name: "IsFavorite", value: "true"))
        }

        if let isResumable, isResumable {
            queryItems.append(URLQueryItem(name: "Filters", value: "IsResumable"))
        }

        let data = try await request(
            path: "/Users/\(userId)/Items",
            queryItems: queryItems
        )

        return try JSONDecoder().decode(ItemsResponse.self, from: data)
    }

    /// Returns every Movie and Series visible to the current user that credits
    /// the person. Jellyfin paginates `/Items`, so keep following pages rather
    /// than silently limiting a person's filmography to the first 100 items.
    func getPersonMedia(personId: String, pageSize: Int = 100) async throws -> [BaseItemDto] {
        let pageSize = max(1, pageSize)
        var startIndex = 0
        var media: [BaseItemDto] = []

        while true {
            try Task.checkCancellation()
            let page = try await getItems(
                includeTypes: [.movie, .series],
                sortBy: "SortName",
                sortOrder: "Ascending",
                limit: pageSize,
                startIndex: startIndex,
                personId: personId
            )
            try Task.checkCancellation()

            guard !page.items.isEmpty else { break }
            media.append(contentsOf: page.items)
            startIndex += page.items.count

            if startIndex >= page.totalRecordCount || page.items.count < pageSize {
                break
            }
        }

        return media
    }

    /// Resolves a person on this server by display name. Person IDs are
    /// server-scoped, so a person ID received from another Jellyfin server
    /// cannot safely be reused when building a multi-server filmography.
    func searchPeople(named name: String, limit: Int = 20) async throws -> [PersonInfo] {
        guard let userId else { throw JellyfinError.notConfigured }

        let data = try await request(path: "/Persons", queryItems: [
            URLQueryItem(name: "SearchTerm", value: name),
            URLQueryItem(name: "UserId", value: userId),
            URLQueryItem(name: "Limit", value: "\(max(1, limit))"),
            URLQueryItem(name: "EnableImages", value: "true")
        ])

        return try JSONDecoder().decode(PeopleResponse.self, from: data).items
    }

    /// Fetches one random item for the Shuffle button. `parentId` is the
    /// library or series id; `itemTypes` scopes to movies or episodes.
    func getRandomItem(parentId: String, itemTypes: [ItemType]) async throws -> BaseItemDto? {
        let response = try await getItems(
            parentId: parentId,
            includeTypes: itemTypes,
            sortBy: "Random",
            limit: 1
        )
        return response.items.first
    }

    /// The device profile sent with every PlaybackInfo request: what the
    /// *engine this playback will use* can play natively, and the ceilings
    /// the server must respect. Internal (not private) so the profile shape
    /// is unit-testable — the `.mpv` shape depends on a key being absent,
    /// which is invisible in any log line.
    func videoDeviceProfile(
        engine: PlaybackEngineKind,
        streamingBitrate: Int,
        maxWidth: Int?,
        supportsDolbyVision: Bool = DeviceMediaCompatibility.deviceSupportsDolbyVision,
        receiver: ReceiverStream? = nil
    ) -> [String: Any] {
        switch engine {
        case .avFoundation:
            if receiver == .safe { return safeReceiverProfile(streamingBitrate: streamingBitrate, maxWidth: maxWidth) }
            var profile = avFoundationDeviceProfile(
                streamingBitrate: streamingBitrate,
                maxWidth: maxWidth,
                supportsDolbyVision: supportsDolbyVision
            )
            // With no way to deliver one, the server burns the subtitle in.
            if receiver != nil { profile["SubtitleProfiles"] = [[String: Any]]() }
            return profile
        case .mpv:
            return directPlayEverythingProfile(streamingBitrate: streamingBitrate, maxWidth: maxWidth)
        }
    }

    /// HEVC dynamic ranges AVPlayer renders correctly here, in Jellyfin's
    /// `VideoRangeType` vocabulary.
    ///
    /// SDR, HDR10 (HDR10+ satisfies it server-side) and HLG always: Apple
    /// devices tone-map HDR for an SDR display. Dolby Vision with an
    /// HDR10/HLG/SDR base layer always too: a player without DV shows the
    /// base. Single-layer DV (Profile 5, `DOVI`) only when this device *and
    /// its current display* can render it (`AVPlayer.availableHDRModes`):
    /// it has no base layer to fall back to and plays with green/purple
    /// colours, so without DV it must not be direct-played or copied — the
    /// server re-encodes it.
    ///
    /// The DV-with-base types were once left off for a non-DV display on the
    /// theory that Jellyfin would then copy them as their base. It doesn't:
    /// it calls the stream VideoRangeTypeNotSupported and re-encodes it, and
    /// its QSV pipeline relabels the HDR as SDR without tone mapping (a 4K
    /// DV Profile 8.1 film, Oct 2026: dull picture, a 4K re-encode restarted
    /// on every resume, black screen and stutter). Listed, the same file is
    /// remuxed: video copied, tagged `hvc1`, fMP4 segments.
    static func supportedHEVCRangeTypes(supportsDolbyVision: Bool) -> [String] {
        let base = ["SDR", "HDR10", "HDR10Plus", "HLG", "DOVIWithHDR10", "DOVIWithHDR10Plus", "DOVIWithHLG", "DOVIWithSDR"]
        return supportsDolbyVision ? base + ["DOVI"] : base
    }

    /// HEVC sample-entry tags AVPlayer renders when it plays a file directly.
    /// `hev1` (and `dvhe`) carry the parameter sets in-band, which AVPlayer
    /// refuses: the audio plays over a black screen. A WEB-DL MP4 tagged
    /// `hev1` did exactly that at Auto while every lower tier (a transcode)
    /// worked.
    static let supportedHEVCCodecTags = ["hvc1", "dvh1"]

    /// The HEVC codec profile: dynamic range and sample-entry tag.
    ///
    /// Both conditions are `IsRequired: false`, so a stream whose range or tag
    /// the server could not determine still direct-plays, as it did before
    /// they existed. MKV sources report no tag, so they are unaffected.
    ///
    /// A tag mismatch is a DIRECT-STREAM reason in Jellyfin
    /// (`StreamBuilder.DirectStreamReasons` includes
    /// `VideoCodecTagNotSupported`): the server remuxes with the video copied
    /// and re-tagged `hvc1`, never re-encoding it. Measured on the server: an
    /// HEVC MP4 failing the tag condition → FFmpeg.Remux, `-codec:v:0 copy
    /// -tag:v:0 hvc1`; a DV MKV → `copy`, as before.
    static func videoRangeCodecProfile(supportsDolbyVision: Bool) -> [String: Any] {
        [
            "Type": "Video",
            "Codec": "hevc",
            "Conditions": [
                [
                    "Condition": "EqualsAny",
                    "Property": "VideoRangeType",
                    "Value": supportedHEVCRangeTypes(supportsDolbyVision: supportsDolbyVision).joined(separator: "|"),
                    "IsRequired": false
                ],
                [
                    "Condition": "EqualsAny",
                    "Property": "VideoCodecTag",
                    "Value": supportedHEVCCodecTags.joined(separator: "|"),
                    "IsRequired": false
                ]
            ]
        ]
    }

    /// A width condition is what actually downscales. MaxStreamingBitrate is
    /// only a ceiling, so a 1080p source already under the cap was passed
    /// straight through and "720p" changed nothing.
    private func widthCodecProfiles(maxWidth: Int?) -> [[String: Any]] {
        maxWidth.map { width in
            [[
                "Type": "Video",
                "Conditions": [[
                    "Condition": "LessThanEqual",
                    "Property": "Width",
                    "Value": "\(width)",
                    "IsRequired": true
                ]]
            ]]
        } ?? []
    }

    private func avFoundationDeviceProfile(streamingBitrate: Int, maxWidth: Int?, supportsDolbyVision: Bool) -> [String: Any] {
        [
            "MaxStreamingBitrate": streamingBitrate,
            "MaxStaticBitrate": 100000000,
            "MusicStreamingTranscodingBitrate": 384000,
            "DirectPlayProfiles": [
                ["Container": "mp4,m4v", "Type": "Video", "VideoCodec": "h264,hevc", "AudioCodec": "aac,ac3,eac3"],
                ["Container": "mov", "Type": "Video", "VideoCodec": "h264,hevc", "AudioCodec": "aac,ac3,eac3"]
            ],
            "TranscodingProfiles": [
                [
                    // fMP4 segments, NOT "ts": AVPlayer does not decode HEVC
                    // inside MPEG-TS segments (Apple's HLS spec requires fMP4
                    // for HEVC), so an mkv HEVC remux in TS played audio over
                    // a black screen (The Crown 4K DV8.1 WEBDL). With "mp4"
                    // the server emits fMP4 segments tagged hvc1 (+PQ range,
                    // DV supplemental codec) that AVPlayer actually renders.
                    "Container": "mp4",
                    "Type": "Video",
                    // HEVC is listed FIRST for the cases that DO transcode the
                    // video (an unsupported source codec, a bitrate cap, or a
                    // remote quality tier). The Apple TV cannot decode 4K H.264
                    // (it caps H.264 at 1080p; 4K needs HEVC), so an h264-first
                    // list would make the server emit undecodable 4K H.264. HEVC
                    // first keeps a 4K transcode decodable (needs the server's
                    // AllowHevcEncoding ON). Most 4K HEVC now stream-copies
                    // (AllowVideoStreamCopy=true) and never reaches this list.
                    "VideoCodec": "hevc,h264",
                    "AudioCodec": "aac,ac3,eac3",
                    "Protocol": "hls",
                    "Context": "Streaming",
                    "MaxAudioChannels": "6",
                    "MinSegments": "2",
                ]
            ],
            "ContainerProfiles": [],
            "CodecProfiles": widthCodecProfiles(maxWidth: maxWidth)
                + [Self.videoRangeCodecProfile(supportsDolbyVision: supportsDolbyVision)],
            "SubtitleProfiles": [
                ["Format": "vtt", "Method": "External"],
                ["Format": "srt", "Method": "External"]
            ]
        ]
    }

    /// `ReceiverStream.safe`: one transcode every AirPlay receiver should
    /// play, and nothing the server could offer instead.
    private func safeReceiverProfile(streamingBitrate: Int, maxWidth: Int?) -> [String: Any] {
        func condition(_ condition: String, _ property: String, _ value: String) -> [String: Any] {
            ["Condition": condition, "Property": property, "Value": value, "IsRequired": false]
        }
        return [
            "MaxStreamingBitrate": streamingBitrate,
            "MaxStaticBitrate": streamingBitrate,
            "MusicStreamingTranscodingBitrate": 384000,
            "DirectPlayProfiles": [[String: Any]](),
            "TranscodingProfiles": [[
                "Container": "ts", "Type": "Video", "VideoCodec": "h264", "AudioCodec": "aac",
                "Protocol": "hls", "Context": "Streaming", "MaxAudioChannels": "2", "MinSegments": "2"
            ]],
            "ContainerProfiles": [[String: Any]](),
            "CodecProfiles": widthCodecProfiles(maxWidth: min(maxWidth ?? ReceiverStream.safeWidth, ReceiverStream.safeWidth)) + [
                ["Type": "Video", "Codec": "h264", "Conditions": [
                    condition("LessThanEqual", "Height", "\(ReceiverStream.safeHeight)"),
                    condition("EqualsAny", "VideoProfile", "high|main|baseline|constrained baseline"),
                    condition("LessThanEqual", "VideoLevel", "42"),
                    condition("LessThanEqual", "VideoBitDepth", "8"),
                    condition("EqualsAny", "VideoRangeType", "SDR")
                ]],
                ["Type": "VideoAudio", "Codec": "aac", "Conditions": [
                    condition("LessThanEqual", "AudioChannels", "2"),
                    condition("LessThanEqual", "AudioSampleRate", "48000")
                ]]
            ],
            "SubtitleProfiles": [[String: Any]]()
        ]
    }

    private func directPlayEverythingProfile(streamingBitrate: Int, maxWidth: Int?) -> [String: Any] {
        // mpv (through FFmpeg) demuxes essentially every
        // container, so the direct-play entry names NO container at all.
        // The "Container" key must be ABSENT — not "", not NSNull(). Jellyfin parses a null/missing
        // container list as "no restriction" (which is what lets MKV
        // direct-play), but an empty string becomes a one-element list
        // [""], which matches nothing and would transcode everything.
        let directPlay: [String: Any] = [
            "Type": "Video",
            "VideoCodec": "h264,hevc,mpeg4,mpeg2video,mpeg1video,vp8,vp9,av1,vc1,"
                + "wmv1,wmv2,wmv3,msmpeg4v1,msmpeg4v2,msmpeg4v3,theora,"
                + "prores,mjpeg,dv,flv1,h263,ffv1,dirac",
            "AudioCodec": "aac,ac3,eac3,dts,truehd,mlp,mp1,mp2,mp3,flac,alac,opus,"
                + "vorbis,speex,wavpack,wmav1,wmav2,wmapro,wmalossless,"
                + "pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,pcm_u8,"
                + "pcm_alaw,pcm_mulaw,pcm_bluray,pcm_dvd,amr_nb,amr_wb,nellymoser"
        ]
        return [
            "MaxStreamingBitrate": streamingBitrate,
            "MaxStaticBitrate": 100000000,
            "MusicStreamingTranscodingBitrate": 384000,
            "DirectPlayProfiles": [directPlay],
            // A transcoding profile stays even though direct play now wins
            // almost always: explicit quality tiers force a transcode and
            // need a URL to come back, and remote playback can exceed the
            // link. Same fMP4-not-ts shape as the AVPlayer profile.
            "TranscodingProfiles": [
                [
                    "Container": "mp4",
                    "Type": "Video",
                    "VideoCodec": "h264,hevc",
                    // Widened vs AVPlayer: mpv decodes all of these in HLS.
                    "AudioCodec": "aac,ac3,eac3,mp3,flac,opus",
                    "Protocol": "hls",
                    "Context": "Streaming",
                    "MaxAudioChannels": "8",
                    "MinSegments": "2",
                ]
            ],
            "ContainerProfiles": [],
            "CodecProfiles": widthCodecProfiles(maxWidth: maxWidth),
            // Embedded formats ride along inside the direct-played file and
            // mpv renders them (incl. ASS styling and image subs), which
            // removes SubtitleCodecNotSupported as a transcode reason.
            "SubtitleProfiles": [
                ["Format": "subrip", "Method": "Embed"],
                ["Format": "ass", "Method": "Embed"],
                ["Format": "ssa", "Method": "Embed"],
                ["Format": "pgssub", "Method": "Embed"],
                ["Format": "dvdsub", "Method": "Embed"],
                ["Format": "vtt", "Method": "Embed"],
                ["Format": "sub", "Method": "Embed"],
                ["Format": "mov_text", "Method": "Embed"],
                ["Format": "vtt", "Method": "External"],
                ["Format": "srt", "Method": "External"],
                ["Format": "ass", "Method": "External"],
                ["Format": "ssa", "Method": "External"]
            ]
        ]
    }

    /// Records what Auto is actually asking the server for. Without this the
    /// only symptom of a bogus cap is an unexplained transcode, which reads as
    /// "the server is struggling" and sends debugging to the wrong place.
    private func logAutoBitrateCap(width: Int?) {
        let status = bandwidthStatus
        logger.info(
            """
            Auto bitrate cap \(status.cap, privacy: .public) bps \
            (\(status.isMeasured ? "measured" : "no measurement", privacy: .public), \
            \(status.isLocalServer ? "local" : "remote", privacy: .public) server), \
            width \(width.map(String.init) ?? "unrestricted", privacy: .public)
            """
        )
    }

    /// The PlaybackInfo request body. Static and pure so its contents are
    /// unit-testable: a missing key here is invisible in any log line and only
    /// shows up as the server quietly choosing something else.
    static func playbackInfoBody(
        userId: String,
        streamingBitrate: Int,
        deviceProfile: [String: Any],
        forceDirectPlay effectiveForceDirectPlay: Bool = false,
        forceTranscode: Bool = false,
        allowVideoStreamCopy: Bool = true,
        allowAudioStreamCopy: Bool = true,
        tracks: StreamTrackRequest
    ) -> [String: Any] {
        // Jellyfin's PlaybackInfo API has no "force direct play" flag.
        // Disabling DirectStream and Transcoding leaves direct play as the
        // only option, so the server either returns the original file or
        // reports the item unplayable (rather than silently remuxing).
        //
        // Conversely, forceTranscode disables DirectPlay and DirectStream so
        // the server MUST return a transcodingUrl that honors the bitrate
        // cap — the quality tiers are caps, not targets, so a direct-played
        // source under the cap would otherwise make the pick a no-op.
        //
        // MaxStreamingBitrate is sent both top-level and inside the device
        // profile: which one the server honors is version-dependent.
        var body: [String: Any] = [
            "UserId": userId,
            "MaxStreamingBitrate": streamingBitrate,
            "DeviceProfile": deviceProfile,
            "EnableDirectPlay": !forceTranscode,
            "EnableDirectStream": !effectiveForceDirectPlay && !forceTranscode,
            "EnableTranscoding": !effectiveForceDirectPlay,
            // Allow video stream-copy (the native-correct path). AVPlayer can't
            // demux MKV, so an MKV goes through HLS — but for content the Apple TV
            // decodes natively (e.g. a 4K HDR10 HEVC remux), the server should
            // stream-COPY the video untouched and only remux the container +
            // transcode incompatible audio (DTS→AAC). That preserves native 4K
            // HDR at near-zero server cost.
            //
            // History: #359 set this false to force a re-encode as a workaround
            // for the stream-copy HLS seek-freeze (jellyfin#16070/#4188 — the
            // playlist grid and the restarted ffmpeg's segment grid diverge on
            // seek). That was unworkable: forcing a real-time re-encode of an
            // 88 GB 4K HDR remux OOM-killed ffmpeg (exit 137) into a restart
            // storm, so 4K titles could not play at all (CoreMediaError -12889).
            // The seek-freeze is handled the way the official clients handle
            // broken playback: an error/stall RECOVERY fallback (see
            // PlayerViewModel.attemptPlaybackRecovery) rebuilds the session at
            // the current position forcing a transcode, escalating to
            // allowVideoStreamCopy=false on a second failure — recovery only,
            // never as the default path.
            "AllowVideoStreamCopy": allowVideoStreamCopy,
            // Copy keeps EAC3/Atmos untouched. Recovery's last resort turns
            // it off (#806): ffmpeg cannot write an fMP4 init for an EAC3
            // track that starts after the first segment.
            "AllowAudioStreamCopy": allowAudioStreamCopy,
            "AutoOpenLiveStream": true
        ]
        // Track selection (#590). MediaSourceId is what makes the server apply
        // the two indexes at all: MediaInfoHelper only copies them onto the
        // source whose id matches. Without them the server picks the audio
        // track from the Jellyfin user's server-side preference (the Audio
        // menu and Preferred Audio Language did nothing on a transcode) and
        // the user's default subtitle, burning it in when it is an image
        // format.
        body["MediaSourceId"] = tracks.mediaSourceId
        body["SubtitleStreamIndex"] = tracks.subtitleStreamIndex
        if let audioStreamIndex = tracks.audioStreamIndex {
            body["AudioStreamIndex"] = audioStreamIndex
        }
        return body
    }

    func getPlaybackInfo(
        itemId: String,
        itemType: ItemType? = nil,
        engine: PlaybackEngineKind,
        maxBitrate: Int? = nil,
        maxWidth: Int? = nil,
        forceDirectPlay: Bool = false,
        forceTranscode: Bool = false,
        allowVideoStreamCopy: Bool = true,
        allowAudioStreamCopy: Bool = true,
        tracks: StreamTrackRequest? = nil
    ) async throws -> PlaybackInfoResponse {
        // Defensive guard: PlaybackInfo for a container type (Series, Season,
        // BoxSet, folder) is a guaranteed server 500 — Jellyfin throws
        // InvalidCastException casting it to IHasMediaSources. Seen in
        // production when a series id reached this call. Callers must resolve
        // to an episode/movie first; refuse here so the mistake is loud and
        // local instead of a cryptic server error mid-playback.
        if let itemType, !itemType.isPlayableMediaType {
            logger.error("Refusing PlaybackInfo POST for non-playable item type \(itemType.rawValue, privacy: .public) (item \(itemId, privacy: .public)) — resolve to an episode/movie first")
            throw JellyfinError.nonPlayableItem(itemType)
        }
        guard let userId else { throw JellyfinError.notConfigured }

        // Auto (no explicit cap) uses the measured connection bandwidth so we
        // don't request more than the link can carry (the cause of remote
        // stalls); explicit picks are honored as-is. A stale measurement kicks
        // a background re-probe but still serves this request.
        if maxBitrate == nil { refreshBandwidthIfStale() }
        let streamingBitrate = maxBitrate ?? autoBitrateCap()

        // A bitrate cap with no width condition makes the server re-encode at
        // the source resolution, so a capped 4K stream was re-encoded at full
        // 4K — the most expensive way to reach the ceiling. An explicit cap
        // with no tier width (the Settings cap) derives a width the cap can
        // carry.
        //
        // Auto (no explicit cap) sends NO width on this first request: the
        // width condition is also evaluated for direct play, so it forced a
        // 4K source that fits under the cap (a 15 Mbps web-DL on a 20 Mbps
        // link) to transcode to 1080p, while a heavier 4K source got a 4K
        // transcode from the player's second pass. The bitrate cap decides
        // direct play; when the server does re-encode, the player's second
        // pass (constrainedAutoOverride / autoReencodeOverride) supplies the
        // width.
        let effectiveMaxWidth = maxWidth
            ?? (maxBitrate == nil ? nil : PlaybackSelection.autoMaxWidth(forBitrateCap: streamingBitrate))

        if maxBitrate == nil { logAutoBitrateCap(width: effectiveMaxWidth) }

        // An explicit quality pick (forceTranscode) beats the global Force
        // Direct Play setting for this request — otherwise the pick could
        // never take effect.
        let effectiveForceDirectPlay = forceDirectPlay && !forceTranscode

        let deviceProfile = videoDeviceProfile(
            engine: engine, streamingBitrate: streamingBitrate, maxWidth: effectiveMaxWidth, receiver: tracks?.receiver
        )

        let body = Self.playbackInfoBody(
            userId: userId,
            streamingBitrate: streamingBitrate,
            deviceProfile: deviceProfile,
            forceDirectPlay: effectiveForceDirectPlay,
            forceTranscode: forceTranscode,
            allowVideoStreamCopy: allowVideoStreamCopy,
            allowAudioStreamCopy: allowAudioStreamCopy,
            // The item's own version is the source the server lists first, so
            // its id is the item id until a response says otherwise (the
            // player re-requests when it does).
            tracks: tracks ?? StreamTrackRequest(mediaSourceId: itemId)
        )

        let bodyData = try JSONSerialization.data(withJSONObject: body)

        let data = try await request(
            path: "/Items/\(itemId)/PlaybackInfo",
            method: "POST",
            queryItems: [URLQueryItem(name: "UserId", value: userId)],
            body: bodyData
        )

        return try JSONDecoder().decode(PlaybackInfoResponse.self, from: data)
    }

    func buildURL(path: String) -> URL? {
        guard let serverURL else { return nil }
        let baseURL = serverURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let fullPath = path.hasPrefix("/") ? path : "/\(path)"
        return URL(string: baseURL + fullPath)
    }

    /// The stream URL AVPlayer should be given for a server-issued HLS
    /// transcoding path.
    struct HLSStreamResolution {
        let url: URL
        /// True when `url` is a single media playlist pinned out of the master
        /// because the master carried Jellyfin's HDR→SDR fallback-hack variants
        /// (see `HLSMultivariantPlaylist`). False means `url` is the master itself.
        let pinnedVariant: Bool
        /// Only set alongside `pinnedVariant`: the master reduced to that same
        /// variant while keeping its trickplay image stream (see
        /// `HLSMultivariantPlaylist.primaryVariantPlaylistKeepingImageStreams`,
        /// #449). Nil when the master has no image stream to keep.
        var pinnedMultivariantPlaylist: String?
    }

    /// Resolves a `transcodingUrl` to what AVPlayer should actually load.
    ///
    /// Fetches the master playlist (cheap: the server starts no ffmpeg until a
    /// segment is requested) and, when it offers stream-copy fallback variants
    /// around a primary variant, returns that primary's media playlist so the
    /// player sees one codec and one segment grid (#443). Any failure to fetch
    /// or read the master falls back to the master URL, which is what was
    /// always handed over before — never worse than the old behaviour.
    func resolveHLSStreamURL(transcodingPath: String) async -> HLSStreamResolution? {
        guard let multivariantURL = buildURL(path: transcodingPath) else { return nil }
        guard multivariantURL.lastPathComponent.lowercased() == "master.m3u8" else {
            return HLSStreamResolution(url: multivariantURL, pinnedVariant: false)
        }

        var request = URLRequest(url: multivariantURL)
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.apple.mpegurl, application/x-mpegURL", forHTTPHeaderField: "Accept")
        // A closed client's session may already be invalidated, and creating
        // a task on it raises an ObjC exception no catch can stop. A player
        // keeps its scoped client across a token change, so a quality, audio
        // or subtitle switch can land here after close: no URL (the caller
        // reports "no stream") rather than a crash. Bracketed like every other
        // session use so close() waits for this fetch to finish.
        guard (try? beginRequest()) != nil else {
            logger.warning("master playlist requested on a closed client")
            return nil
        }
        defer { endRequest() }
        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let playlist = String(data: data, encoding: .utf8) else {
                logger.warning("master playlist fetch failed; using master URL")
                return HLSStreamResolution(url: multivariantURL, pinnedVariant: false)
            }
            if let pinned = HLSMultivariantPlaylist.singlePrimaryVariantURL(playlist: playlist, multivariantURL: multivariantURL) {
                logger.info("master playlist carries stream-copy fallback variants; pinning the primary variant")
                return HLSStreamResolution(
                    url: pinned,
                    pinnedVariant: true,
                    pinnedMultivariantPlaylist: HLSMultivariantPlaylist.primaryVariantPlaylistKeepingImageStreams(
                        playlist: playlist,
                        multivariantURL: multivariantURL
                    )
                )
            }
            return HLSStreamResolution(url: multivariantURL, pinnedVariant: false)
        } catch {
            // No URL in the log: the query carries the api_key.
            logger.warning("master playlist fetch threw \(String(describing: type(of: error)), privacy: .public); using master URL")
            return HLSStreamResolution(url: multivariantURL, pinnedVariant: false)
        }
    }

    func getPlaybackURL(itemId: String, mediaSourceId: String, container: String? = nil) -> URL? {
        guard let serverURL, let accessToken else {
            return nil
        }

        var components = URLComponents(string: serverURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")))

        let ext = container ?? "mp4"
        components?.path += "/Videos/\(itemId)/stream.\(ext)"
        components?.queryItems = [
            URLQueryItem(name: "Static", value: "true"),
            URLQueryItem(name: "MediaSourceId", value: mediaSourceId),
            URLQueryItem(name: "Container", value: ext),
            // api_key stays in the URL here on purpose: this URL is handed to
            // AVPlayer, which fetches the stream (and HLS sub-requests) itself
            // and has no supported way to attach auth headers. Everywhere we
            // control the fetch (URLSession), the token goes in the
            // `Authorization: MediaBrowser …` header (`authorizationHeader`).
            URLQueryItem(name: "api_key", value: accessToken),
            URLQueryItem(name: "DeviceId", value: deviceId)
        ]

        return components?.url
    }

    /// Direct audio stream for a theme. `/Audio/{id}/universal` returns 400
    /// without a full device profile; `stream.mp3` serves the file as-is,
    /// which is what a theme is.
    func getAudioStreamURL(itemId: String) -> URL? {
        guard let serverURL, let accessToken else { return nil }
        var components = URLComponents(string: serverURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        components?.path += "/Audio/\(itemId)/stream.mp3"
        components?.queryItems = [
            URLQueryItem(name: "Static", value: "true"),
            // api_key stays in the URL because AVPlayer fetches this itself and
            // has no supported way to attach auth headers - same reasoning as
            // getPlaybackURL above.
            URLQueryItem(name: "api_key", value: accessToken),
            URLQueryItem(name: "DeviceId", value: deviceId)
        ]
        return components?.url
    }

    /// A small HLS stream of a local trailer for the detail-screen hero (#658).
    ///
    /// Trailarr writes MKV/VP9/Opus trailers, which AVPlayer can't open, so
    /// this always asks for a transcode (no direct play, no video stream copy)
    /// capped by `HeroTrailerStream.limits(for:)`: 1080p on a TV or tablet,
    /// 720p on a phone. Nil on any failure — a hero trailer is never worth an
    /// error.
    func heroTrailerStream(trailerId: String, screen: HeroTrailerStream.Screen) async -> HeroTrailerStream? {
        let limits = HeroTrailerStream.limits(for: screen)
        do {
            let info = try await getPlaybackInfo(
                itemId: trailerId,
                engine: .avFoundation,
                maxBitrate: limits.maxBitrate,
                maxWidth: limits.maxWidth,
                forceTranscode: true,
                allowVideoStreamCopy: false
            )
            guard let path = info.mediaSources?.first?.transcodingUrl,
                  let resolved = await resolveHLSStreamURL(transcodingPath: path) else { return nil }
            return HeroTrailerStream(url: resolved.url, playSessionId: info.playSessionId)
        } catch {
            logger.debug("hero trailer stream unavailable: \(String(describing: type(of: error)), privacy: .public)")
            return nil
        }
    }

    /// A channel's logo (plugin 0.8.0+). The key is in the URL so a seasonal
    /// swap is a new URL rather than a stale cached image; `mono` is the white
    /// version laid over the picture.
    func channelLogoURL(channelId: String, key: String, mono: Bool = false) -> URL? {
        guard let serverURL,
              var components = URLComponents(
                url: serverURL.appendingPathComponent("/VirtualChannels/\(channelId)/Logo"),
                resolvingAgainstBaseURL: false
              ) else { return nil }
        components.queryItems = [URLQueryItem(name: "key", value: key)]
            + (mono ? [URLQueryItem(name: "style", value: "mono")] : [])
        return components.url
    }

    /// Query for an `/Items/{id}/Images/{type}` URL. `tag` is the image's
    /// Jellyfin tag (`ImageTags[type]`, `BackdropImageTags[0]`, …): it changes
    /// when the server's picture changes, so including it makes the URL — and
    /// the image cache key — change too. Omitted when unknown.
    nonisolated static func imageQueryItems(maxWidth: Int, tag: String?) -> [URLQueryItem] {
        var items = [URLQueryItem(name: "maxWidth", value: "\(maxWidth)")]
        if let tag, !tag.isEmpty {
            items.append(URLQueryItem(name: "tag", value: tag))
        }
        return items
    }

    func imageURL(itemId: String, imageType: String = "Primary", maxWidth: Int = 400, tag: String? = nil) -> URL? {
        guard let serverURL else { return nil }

        guard var components = URLComponents(url: serverURL.appendingPathComponent("/Items/\(itemId)/Images/\(imageType)"), resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.queryItems = Self.imageQueryItems(maxWidth: maxWidth, tag: tag)

        return components.url
    }

    /// The server an image URL is built against when the caller names none.
    /// A scoped client's own server, always: falling back to the global
    /// `serverURL` key sent a scoped client's artwork to whichever server is
    /// active (#999). The shared client follows the active server, which is
    /// what that key mirrors; it is deliberately not repointed by a
    /// temporary server scope, so Home's rows keep the active server's art.
    nonisolated private var imageBaseURL: URL? {
        if let scopedImageBase { return scopedImageBase.withLock { $0 } }
        return UserDefaults.standard.string(forKey: "serverURL").flatMap(URL.init(string:))
    }

    nonisolated func userImageURL(userId: String, maxWidth: Int = 100) -> URL? {
        guard let url = imageBaseURL else { return nil }

        guard var components = URLComponents(url: url.appendingPathComponent("/Users/\(userId)/Images/Primary"), resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.queryItems = [
            URLQueryItem(name: "maxWidth", value: "\(maxWidth)")
        ]

        return components.url
    }

    nonisolated func personImageURL(
        personId: String,
        maxWidth: Int = 150,
        tag: String? = nil,
        serverURL overrideServerURL: URL? = nil
    ) -> URL? {
        guard let url = overrideServerURL ?? imageBaseURL else { return nil }

        guard var components = URLComponents(url: url.appendingPathComponent("/Items/\(personId)/Images/Primary"), resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.queryItems = Self.imageQueryItems(maxWidth: maxWidth, tag: tag)

        return components.url
    }

    /// Synchronous image URL builder: `overrideServerURL`, else `imageBaseURL`.
    nonisolated func syncImageURL(
        itemId: String,
        imageType: String = "Primary",
        maxWidth: Int = 400,
        tag: String? = nil,
        serverURL overrideServerURL: URL? = nil
    ) -> URL? {
        guard let url = overrideServerURL ?? imageBaseURL else { return nil }

        guard var components = URLComponents(url: url.appendingPathComponent("/Items/\(itemId)/Images/\(imageType)"), resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.queryItems = Self.imageQueryItems(maxWidth: maxWidth, tag: tag)

        return components.url
    }

    /// Fetches this device's own session from the server — the authoritative
    /// view of how playback is actually being delivered (DirectPlay vs a
    /// remux with video copied vs a full transcode, and why).
    struct PublicSystemInfo: Codable {
        let serverName: String?
        enum CodingKeys: String, CodingKey { case serverName = "ServerName" }
    }

    /// Unauthenticated server info — used to label saved servers. Only called
    /// while signing in, so it runs on the short sign-in budget.
    func getPublicSystemInfo() async throws -> PublicSystemInfo {
        let data = try await request(path: "/System/Info/Public", isSignInStep: true)
        return try JSONDecoder().decode(PublicSystemInfo.self, from: data)
    }

    /// Whether the configured server answers: an unauthenticated
    /// `GET /System/Info/Public` on a short-timeout session that does not wait
    /// for connectivity, and the answer must be Jellyfin's own (see
    /// `isJellyfinPublicInfoResponse`). With no server configured there is
    /// nothing to be unreachable, so that reports true.
    func probeReachability() async -> Bool {
        guard let serverURL else { return true }
        var request = URLRequest(url: serverURL.appendingPathComponent("/System/Info/Public"))
        request.timeoutInterval = ServerReachabilityTracker.probeTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard (try? beginRequest()) != nil else { return false }
        defer { endRequest() }
        do {
            let (data, response) = try await probeSession.data(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            return Self.isJellyfinPublicInfoResponse(statusCode: http.statusCode, body: data)
        } catch {
            return false
        }
    }

    /// The fields of `/System/Info/Public` that only a Jellyfin server sends.
    private struct ReachabilityInfo: Decodable {
        let id: String?
        let version: String?
        enum CodingKeys: String, CodingKey {
            case id = "Id"
            case version = "Version"
        }
    }

    /// Whether a probe answer came from a Jellyfin server: a 2xx whose body
    /// decodes as public system info carrying the server's `Id` and `Version`.
    /// The old rule, "anything short of a 5xx", took a captive portal's (or a
    /// wrong proxy's) 200 HTML page for the server: the app stayed "online",
    /// every list failed to decode, and the offline library with the viewer's
    /// downloads never appeared.
    static func isJellyfinPublicInfoResponse(statusCode: Int, body: Data) -> Bool {
        guard (200..<300).contains(statusCode),
              let info = try? JSONDecoder().decode(ReachabilityInfo.self, from: body),
              let id = info.id, !id.isEmpty,
              let version = info.version, !version.isEmpty else { return false }
        return true
    }

    /// Transport failures (and gateway errors) that suggest the server itself
    /// is gone, as opposed to a bad request or a permissions answer.
    static func indicatesServerUnreachable(_ error: Error) -> Bool {
        if let jellyfinError = error as? JellyfinError,
           case .httpError(let statusCode) = jellyfinError {
            return [502, 503, 504].contains(statusCode)
        }
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
             .dnsLookupFailed, .notConnectedToInternet:
            return true
        default:
            return false
        }
    }

    /// Tells the network monitor a request to this client's server failed in
    /// a way that suggests the server is unreachable, so it can probe.
    private func noteFailureIfUnreachable(statusCode: Int) {
        guard (502...504).contains(statusCode) else { return }
        noteFailureIfUnreachable(JellyfinError.httpError(statusCode: statusCode))
    }

    private func noteFailureIfUnreachable(_ error: Error) {
        guard Self.indicatesServerUnreachable(error) else { return }
        let failedServerURL = serverURL
        Task { @MainActor in
            NetworkMonitor.shared.noteServerRequestFailure(serverURL: failedServerURL)
        }
    }

    func getOwnSession() async throws -> SessionInfoDto? {
        let data = try await request(
            path: "/Sessions",
            queryItems: [URLQueryItem(name: "DeviceId", value: deviceId)]
        )
        let sessions = try JSONDecoder().decode([SessionInfoDto].self, from: data)
        return sessions.first(where: { $0.nowPlayingItemId?.id != nil }) ?? sessions.first
    }

    func reportPlaybackStart(itemId: String, positionTicks: Int64 = 0, playSessionId: String? = nil, playMethod: String = "DirectStream") async throws {
        var body: [String: Any] = [
            "ItemId": itemId,
            "PositionTicks": positionTicks,
            "IsPaused": false,
            "PlayMethod": playMethod
        ]
        if let playSessionId {
            body["PlaySessionId"] = playSessionId
        }

        let bodyData = try JSONSerialization.data(withJSONObject: body)

        _ = try await request(
            path: "/Sessions/Playing",
            method: "POST",
            body: bodyData
        )
    }

    func reportPlaybackProgress(itemId: String, positionTicks: Int64, isPaused: Bool, playSessionId: String? = nil) async throws {
        var body: [String: Any] = [
            "ItemId": itemId,
            "PositionTicks": positionTicks,
            "IsPaused": isPaused
        ]
        if let playSessionId {
            body["PlaySessionId"] = playSessionId
        }

        let bodyData = try JSONSerialization.data(withJSONObject: body)

        _ = try await request(
            path: "/Sessions/Playing/Progress",
            method: "POST",
            body: bodyData
        )
    }

    func reportPlaybackStopped(itemId: String, positionTicks: Int64, playSessionId: String? = nil) async throws {
        var body: [String: Any] = [
            "ItemId": itemId,
            "PositionTicks": positionTicks
        ]
        if let playSessionId {
            body["PlaySessionId"] = playSessionId
        }

        let bodyData = try JSONSerialization.data(withJSONObject: body)

        _ = try await request(
            path: "/Sessions/Playing/Stopped",
            method: "POST",
            body: bodyData
        )
    }

    /// Tells the server to kill the ffmpeg transcode belonging to a play
    /// session. Without this, changing quality (or leaving the player) left
    /// the old transcode running server-side.
    func stopActiveEncoding(playSessionId: String) async throws {
        _ = try await request(
            path: "/Videos/ActiveEncodings",
            method: "DELETE",
            queryItems: [
                URLQueryItem(name: "deviceId", value: deviceId),
                URLQueryItem(name: "playSessionId", value: playSessionId)
            ]
        )
    }

    // MARK: - Remote control (#723)

    /// What this device tells the server it accepts from a remote controller
    /// (the admin dashboard's Stop and Message). `SupportsMediaControl` plus an
    /// open `/socket` is what makes Jellyfin report `SupportsRemoteControl`.
    /// Playstate `Stop` needs no entry: `SupportedCommands` lists only
    /// GeneralCommand names. `PlayableMediaTypes` stays empty so Sashimi is
    /// not offered as a "Play on" cast target it cannot honour.
    static let remoteControlCapabilities: [String: Any] = [
        "PlayableMediaTypes": [String](),
        "SupportedCommands": ["DisplayMessage"],
        "SupportsMediaControl": true,
        "SupportsPersistentIdentifier": true
    ]

    func registerRemoteControlCapabilities() async throws {
        let body = try JSONSerialization.data(withJSONObject: Self.remoteControlCapabilities)
        _ = try await request(path: "/Sessions/Capabilities/Full", method: "POST", body: body)
    }

    /// The `/socket` request for this client's server, or nil while signed out.
    ///
    /// The token travels in the Authorization header, never the URL: the live
    /// Jellyfin 12.2 server answers `/socket?api_key=` with 403, and a URL is
    /// what ends up in proxy logs.
    func remoteControlSocketRequest() -> URLRequest? {
        // A closed client has no socket session to open it on.
        guard !isClosed, let serverURL, accessToken != nil,
              var components = URLComponents(
                url: serverURL.appendingPathComponent("socket"),
                resolvingAgainstBaseURL: false
              ) else { return nil }
        switch components.scheme?.lowercased() {
        case "https": components.scheme = "wss"
        case "http": components.scheme = "ws"
        default: return nil
        }
        components.query = nil
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        return request
    }

    /// Nil once the client is closed: its socket session may already be
    /// invalidated, and creating a task on it raises an uncatchable ObjC
    /// exception. A socket opened before close() is cancelled by the
    /// invalidation, which the remote-control session treats as a drop.
    func makeRemoteControlSocket(_ request: URLRequest) -> URLSessionWebSocketTask? {
        guard !isClosed else { return nil }
        return socketSession.webSocketTask(with: request)
    }

    func getSeasons(seriesId: String) async throws -> [BaseItemDto] {
        guard let userId else { throw JellyfinError.notConfigured }

        let data = try await request(
            path: "/Shows/\(seriesId)/Seasons",
            queryItems: [
                URLQueryItem(name: "UserId", value: userId),
                URLQueryItem(name: "Fields", value: "Overview,PrimaryImageAspectRatio")
            ]
        )

        let response = try JSONDecoder().decode(ItemsResponse.self, from: data)
        return response.items
    }

    func getEpisodes(seriesId: String, seasonId: String? = nil) async throws -> [BaseItemDto] {
        guard let userId else { throw JellyfinError.notConfigured }

        var queryItems = [
            URLQueryItem(name: "UserId", value: userId),
            URLQueryItem(name: "Fields", value: "Overview,PrimaryImageAspectRatio,CommunityRating,ImageTags,PremiereDate,MediaStreams"),
            URLQueryItem(name: "EnableImageTypes", value: "Primary,Thumb")
        ]

        if let seasonId {
            queryItems.append(URLQueryItem(name: "SeasonId", value: seasonId))
        }

        let data = try await request(
            path: "/Shows/\(seriesId)/Episodes",
            queryItems: queryItems
        )

        let response = try JSONDecoder().decode(ItemsResponse.self, from: data)
        return response.items
    }

    func search(query: String, limit: Int = 50) async throws -> [BaseItemDto] {
        guard let userId else { throw JellyfinError.notConfigured }

        let data = try await request(
            path: "/Users/\(userId)/Items",
            queryItems: [
                URLQueryItem(name: "SearchTerm", value: query),
                URLQueryItem(name: "Limit", value: "\(limit)"),
                URLQueryItem(name: "Fields", value: "Overview,PrimaryImageAspectRatio,CommunityRating,OfficialRating,Genres,Taglines,ProductionYear,PremiereDate,ParentBackdropImageTags,BackdropImageTags,UserData,ParentId,Path,LibraryName,MediaStreams,ProviderIds"),
                URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Thumb"),
                URLQueryItem(name: "IncludeItemTypes", value: "Movie,Series"),
                URLQueryItem(name: "Recursive", value: "true")
            ]
        )

        let response = try JSONDecoder().decode(ItemsResponse.self, from: data)
        return response.items
    }

    /// Marks an item (episode, movie, or a whole season / series) watched,
    /// then tells open screens so their checkmarks follow (#750).
    func markPlayed(itemId: String) async throws {
        guard let userId else { throw JellyfinError.notConfigured }
        _ = try await request(path: "/Users/\(userId)/PlayedItems/\(itemId)", method: "POST")
        await PlayedStateChange(itemId: itemId, played: true).post()
    }

    func markUnplayed(itemId: String) async throws {
        guard let userId else { throw JellyfinError.notConfigured }
        _ = try await request(path: "/Users/\(userId)/PlayedItems/\(itemId)", method: "DELETE")
        await PlayedStateChange(itemId: itemId, played: false).post()
    }

    func markFavorite(itemId: String) async throws {
        guard let userId else { throw JellyfinError.notConfigured }
        _ = try await request(path: "/Users/\(userId)/FavoriteItems/\(itemId)", method: "POST")
    }

    func removeFavorite(itemId: String) async throws {
        guard let userId else { throw JellyfinError.notConfigured }
        _ = try await request(path: "/Users/\(userId)/FavoriteItems/\(itemId)", method: "DELETE")
    }

    /// Set (or clear, with 0) the user's resume position, leaving watched
    /// state alone. Jellyfin 10.9+ takes `/UserItems/{id}/UserData`; older
    /// servers answer it 404 and take the per-user route instead.
    func setPlaybackPosition(itemId: String, ticks: Int64) async throws {
        guard let userId else { throw JellyfinError.notConfigured }
        let body = try JSONEncoder().encode(["PlaybackPositionTicks": ticks])
        do {
            _ = try await request(
                path: "/UserItems/\(itemId)/UserData",
                method: "POST",
                queryItems: [URLQueryItem(name: "userId", value: userId)],
                body: body
            )
        } catch JellyfinError.httpError(statusCode: let status) where status == 404 || status == 405 {
            _ = try await request(path: "/Users/\(userId)/Items/\(itemId)/UserData", method: "POST", body: body)
        }
    }

    /// Ask the Continue Watching plugin to hide an episode's series from Next
    /// Up. False when the server has no plugin, or one without the endpoint
    /// (404): the caller then keeps the hide on this device.
    func hideFromContinueWatching(episodeId: String) async throws -> Bool {
        guard let userId else { throw JellyfinError.notConfigured }
        do {
            _ = try await request(
                path: "/ContinueWatching/Hidden/\(episodeId)",
                method: "POST",
                queryItems: [URLQueryItem(name: "userId", value: userId)]
            )
            return true
        } catch JellyfinError.httpError(statusCode: 404) {
            return false
        }
    }

    /// Undo `hideFromContinueWatching`. Idempotent; a server without the
    /// endpoint has nothing to undo.
    func unhideFromContinueWatching(episodeId: String) async throws {
        guard let userId else { throw JellyfinError.notConfigured }
        do {
            _ = try await request(
                path: "/ContinueWatching/Hidden/\(episodeId)",
                method: "DELETE",
                queryItems: [URLQueryItem(name: "userId", value: userId)]
            )
        } catch JellyfinError.httpError(statusCode: 404) {
            return
        }
    }

    func deleteItem(itemId: String) async throws {
        _ = try await request(path: "/Items/\(itemId)", method: "DELETE")
    }

    func refreshMetadata(itemId: String, replaceImages: Bool = false) async throws {
        var queryItems = [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "MetadataRefreshMode", value: "FullRefresh"),
            URLQueryItem(name: "ImageRefreshMode", value: "FullRefresh")
        ]
        if replaceImages {
            queryItems.append(URLQueryItem(name: "ReplaceAllImages", value: "true"))
        }
        _ = try await request(path: "/Items/\(itemId)/Refresh", method: "POST", queryItems: queryItems)
    }

    // MARK: - Editing (administrators)
    //
    // Somebody waits for what is read here, and the page may stay open until
    // it is in: asked once, on the sign-in steps' short budget.

    /// All the server says about a title, as it came: to change some of it and
    /// give the whole back (`updateItem`).
    func getItemToEdit(itemId: String) async throws -> Data {
        guard let userId else { throw JellyfinError.notConfigured }
        return try await request(path: "/Users/\(userId)/Items/\(itemId)", isSignInStep: true)
    }

    /// Replaces a title's details with `item`, which has to be whole.
    func updateItem(itemId: String, item: Data) async throws {
        _ = try await request(path: "/Items/\(itemId)", method: "POST", body: item)
    }

    func getArtwork(itemId: String) async throws -> [TitleArtwork] {
        try JSONDecoder().decode([TitleArtwork].self, from: try await request(path: "/Items/\(itemId)/Images", isSignInStep: true))
    }

    /// What the server's providers have for a title, in its own language or in
    /// all of them. Asked once too, but the server has to ask the providers:
    /// that may take a while, and the page can be closed meanwhile.
    func getOfferedArtwork(itemId: String, type: String, allLanguages: Bool) async throws -> [OfferedArtwork] {
        let data = try await request(path: "/Items/\(itemId)/RemoteImages", queryItems: [
            URLQueryItem(name: "type", value: type),
            URLQueryItem(name: "includeAllLanguages", value: String(allLanguages))
        ], retryCount: maxRetries)
        return try JSONDecoder().decode(OfferedArtworkPage.self, from: data).images ?? []
    }

    /// The server fetches the picture at `url` itself. Asked only once: a
    /// backdrop would be added again.
    func useArtwork(itemId: String, type: String, url: String) async throws {
        _ = try await request(path: "/Items/\(itemId)/RemoteImages/Download", method: "POST", queryItems: [
            URLQueryItem(name: "type", value: type),
            URLQueryItem(name: "imageUrl", value: url)
        ])
    }

    /// Asked only once: the next backdrop has moved up to its place by then.
    func deleteArtwork(itemId: String, artwork: TitleArtwork) async throws {
        _ = try await request(
            path: "/Items/\(itemId)/Images/\(artwork.type)/\(artwork.index ?? 0)", method: "DELETE", retryCount: maxRetries)
    }

    func getItem(itemId: String) async throws -> BaseItemDto {
        guard let userId else { throw JellyfinError.notConfigured }

        let data = try await request(
            path: "/Users/\(userId)/Items/\(itemId)",
            queryItems: [
                URLQueryItem(name: "Fields", value: "Overview,PrimaryImageAspectRatio,CommunityRating,OfficialRating,Genres,Taglines,People,UserData,Chapters,ParentBackdropImageTags,RemoteTrailers,LocalTrailerCount,SeriesName,SeriesId,SeasonId,ParentId,IndexNumber,ParentIndexNumber,RunTimeTicks,ProductionYear,PremiereDate,LibraryName,MediaStreams,ProviderIds,Trickplay,CanDelete"),
                URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Thumb,Logo")
            ]
        )

        return try JSONDecoder().decode(BaseItemDto.self, from: data)
    }

    /// The current user's view of specific items in one request. Downloads
    /// use it for fresh watched/progress marks and the community rating
    /// without a request per item; only UserData is asked for as a field
    /// (CommunityRating comes with every item).
    func getItemsWithUserData(itemIds: [String]) async throws -> [BaseItemDto] {
        guard let userId else { throw JellyfinError.notConfigured }
        guard !itemIds.isEmpty else { return [] }

        let data = try await request(
            path: "/Users/\(userId)/Items",
            queryItems: [
                URLQueryItem(name: "Ids", value: itemIds.joined(separator: ",")),
                URLQueryItem(name: "Fields", value: "UserData"),
                URLQueryItem(name: "EnableImages", value: "false")
            ]
        )
        return try JSONDecoder().decode(ItemsResponse.self, from: data).items
    }

    /// Local trailer items (from Trailarr etc.) that Jellyfin exposes as
    /// playable Trailer items. The endpoint returns a JSON array directly.
    func getLocalTrailers(itemId: String) async throws -> [BaseItemDto] {
        guard let userId else { throw JellyfinError.notConfigured }
        let data = try await request(path: "/Users/\(userId)/Items/\(itemId)/LocalTrailers", queryItems: [])
        return (try? JSONDecoder().decode([BaseItemDto].self, from: data)) ?? []
    }

    /// Theme songs Jellyfin has for an item. Populated by the Theme Songs
    /// server plugin, which writes `theme.mp3` into the series folder.
    /// Returns an empty array when the series has none — roughly 40% of a
    /// typical library, which is normal and not an error.
    func getThemeSongs(itemId: String) async throws -> [BaseItemDto] {
        let data = try await request(path: "/Items/\(itemId)/ThemeMedia", queryItems: [])
        let decoded = try? JSONDecoder().decode(ThemeMediaResponse.self, from: data)
        return decoded?.themeSongsResult?.items ?? []
    }

    func getItemAncestors(itemId: String) async throws -> [BaseItemDto] {
        guard let userId else { throw JellyfinError.notConfigured }

        let data = try await request(path: "/Items/\(itemId)/Ancestors", queryItems: [
            URLQueryItem(name: "UserId", value: userId)
        ])

        return try JSONDecoder().decode([BaseItemDto].self, from: data)
    }

    /// Fetch skip segments (intro / credits / recap / preview) for an item.
    ///
    /// The server's native Media Segments API (`/MediaSegments/{itemId}`,
    /// Jellyfin 10.10+) is the primary source: it is a server contract, and
    /// every provider writes into it. We used to read the Intro Skipper
    /// plugin's private `/Episode/{itemId}/IntroSkipperSegments` route
    /// instead, and plugin 12 deleted it — the second time a private plugin
    /// route has silently removed the skip button. That route stays only as a
    /// fallback for servers older than 10.10 (native 404) or plugins that
    /// never populated the native table (native empty).
    func getMediaSegments(itemId: String) async throws -> [MediaSegmentDto] {
        do {
            let data = try await request(path: "/MediaSegments/\(itemId)")
            let segments = try JSONDecoder().decode(MediaSegmentsResponse.self, from: data).items.map(\.segment)
            if !segments.isEmpty {
                return segments
            }
        } catch JellyfinError.httpError(let statusCode) where statusCode == 404 {
            // Pre-10.10 server: the endpoint doesn't exist. Try the plugin.
        }
        return try await legacyIntroSkipperSegments(itemId: itemId)
    }

    // MARK: - Virtual channels

    /// Channels published by the Channels plugin.
    ///
    /// The route is `/VirtualChannels` rather than `/Channels` because Jellyfin
    /// already owns the latter; registering a second controller there makes
    /// every request fail with an ambiguous-match error rather than shadowing it.
    ///
    /// A server without the plugin answers 404, which is "no channels" and not
    /// an error — the feature simply is not installed.
    func getVirtualChannels() async throws -> [VirtualChannel] {
        do {
            let data = try await request(path: "/VirtualChannels")
            return try JSONDecoder().decode([VirtualChannel].self, from: data)
        } catch JellyfinError.httpError(let statusCode) where statusCode == 404 {
            return []
        }
    }

    /// Every channel's schedule for the next `hours` hours.
    ///
    /// One request for all channels: the guide draws every row at once, so a
    /// call per channel would fill the grid a row at a time.
    func getChannelGuide(hours: Double = 3) async throws -> [ChannelGuide] {
        do {
            // Query goes through queryItems, never the path: request() builds the
            // URL with appendingPathComponent, which percent-encodes the "?" and
            // turns the whole thing into a path segment the server 404s on.
            let data = try await request(
                path: "/VirtualChannels/Guide",
                queryItems: [URLQueryItem(name: "hours", value: String(hours))]
            )
            return try JSONDecoder().decode([ChannelGuide].self, from: data)
        } catch JellyfinError.httpError(let statusCode) where statusCode == 404 {
            return []
        }
    }

    /// What `channelId` is airing right now.
    ///
    /// Returns `nil` when the channel is off air. The server answers 204 for
    /// that, because a gap in the broadcast day is a normal state rather than a
    /// failure, and a client should say "off air" instead of showing an error.
    func getChannelNowPlaying(channelId: String) async throws -> ChannelNowPlaying? {
        let data: Data
        do {
            data = try await request(path: "/VirtualChannels/\(channelId)/NowPlaying")
        } catch JellyfinError.httpError(let statusCode) where statusCode == 404 {
            return nil
        }

        // 204 arrives as an empty body rather than as an error.
        guard !data.isEmpty else { return nil }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ChannelNowPlaying.self, from: data)
    }

    /// A logo the plugin ships, by key — for the logo picker, where there is
    /// no channel yet to ask for its logo.
    func channelLogoURL(key: String, mono: Bool = false) -> URL? {
        guard let serverURL,
              var components = URLComponents(
                url: serverURL.appendingPathComponent("/VirtualChannels/Logos/\(key)"),
                resolvingAgainstBaseURL: false
              ) else { return nil }
        components.queryItems = mono ? [URLQueryItem(name: "style", value: "mono")] : nil
        return components.url
    }

    // MARK: - Server dashboard (admin)

    /// Sessions active in the last 16 minutes, as jellyfin-web's dashboard asks.
    func getActiveSessions() async throws -> [DashboardSession] {
        let data = try await request(
            path: "/Sessions",
            queryItems: [URLQueryItem(name: "activeWithinSeconds", value: "960")]
        )
        return try JSONDecoder().decode([DashboardSession].self, from: data)
    }

    func getActivityLog(limit: Int) async throws -> [ActivityLogEntry] {
        let data = try await request(
            path: "/System/ActivityLog/Entries",
            queryItems: [URLQueryItem(name: "limit", value: String(limit))]
        )
        return try JSONDecoder().decode(ActivityLogPage.self, from: data).items
    }

    func getScheduledTasks() async throws -> [ScheduledTaskInfo] {
        try JSONDecoder().decode([ScheduledTaskInfo].self, from: try await request(path: "/ScheduledTasks"))
    }

    func getDashboardSystemInfo() async throws -> DashboardSystemInfo {
        try JSONDecoder().decode(DashboardSystemInfo.self, from: try await request(path: "/System/Info"))
    }

    // MARK: - Server plugins (Settings › Server Plugins)

    /// Every installed plugin with its version and status. Admin only: a
    /// non-admin gets 403, and the caller falls back to probing routes.
    /// Single attempt (no retry backoff): the screen has its own Retry, and a
    /// dead server should say so in seconds, not after the retry ladder.
    func getInstalledPlugins() async throws -> [InstalledPluginInfo] {
        let data = try await request(path: "/Plugins", retryCount: maxRetries)
        return try JSONDecoder().decode([InstalledPluginInfo].self, from: data)
    }

    /// Whether a plugin's own route exists on this server, for users who
    /// can't read `/Plugins`. 2xx, or a 403 that proves the route is there,
    /// means detected; 404 means nothing owns it; anything else (a network
    /// failure, a 5xx) says nothing about the plugin, so it is `.failed`
    /// rather than "not detected".
    func probePluginRoute(path: String, query: [URLQueryItem]) async -> PluginProbeResult {
        do {
            _ = try await request(path: path, queryItems: query.isEmpty ? nil : query, retryCount: maxRetries)
            return .detected
        } catch JellyfinError.httpError(statusCode: 404) {
            return .notDetected
        } catch JellyfinError.httpError(statusCode: 403) {
            return .detected
        } catch {
            return .failed
        }
    }

    /// Server name and Jellyfin version for the Server Plugins header. The
    /// public endpoint, so it reads the same for admins and everyone else.
    func getPublicServerInfo() async throws -> DashboardSystemInfo {
        try JSONDecoder().decode(DashboardSystemInfo.self, from: try await request(path: "/System/Info/Public", retryCount: maxRetries))
    }

    /// Nil on a server without the storage endpoint (it is newer than 10.10).
    func getStorageInfo() async throws -> SystemStorageInfo? {
        do {
            return try JSONDecoder().decode(SystemStorageInfo.self, from: try await request(path: "/System/Info/Storage"))
        } catch JellyfinError.httpError(statusCode: 404) {
            return nil
        }
    }

    func getEncodingOptions() async throws -> EncodingOptionsSummary {
        try JSONDecoder().decode(EncodingOptionsSummary.self, from: try await request(path: "/System/Configuration/encoding"))
    }

    func stopPlayback(sessionId: String) async throws {
        _ = try await request(path: "/Sessions/\(sessionId)/Playing/Stop", method: "POST")
    }

    /// A short message on the viewer's screen, gone after ten seconds.
    func sendMessage(sessionId: String, text: String) async throws {
        let body: [String: Any] = ["Header": "Sashimi", "Text": text, "TimeoutMs": 10_000]
        _ = try await request(
            path: "/Sessions/\(sessionId)/Message",
            method: "POST",
            body: try JSONSerialization.data(withJSONObject: body)
        )
    }

    // MARK: - Shared lists (playlists)

    /// What a poster card needs, and what a list's Spotlight shows (overview,
    /// genres, runtime).
    private static let listEntryFields = "PrimaryImageAspectRatio,UserData,SeriesName,SeriesId,SeasonId,ParentIndexNumber,IndexNumber,ProductionYear,OfficialRating,LibraryName,Overview,Genres,RunTimeTicks"

    private func listBody(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    /// Your own lists and everyone's public lists.
    func getPlaylists() async throws -> [BaseItemDto] {
        guard let userId else { throw JellyfinError.notConfigured }
        let data = try await request(path: "/Items", queryItems: [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: "Playlist"),
            URLQueryItem(name: "userId", value: userId),
            URLQueryItem(name: "SortBy", value: "SortName"),
            URLQueryItem(name: "EnableImageTypes", value: "Primary")
        ])
        return try JSONDecoder().decode(LooseItemsResponse.self, from: data).items
    }

    /// A 404 means the list is gone or no longer visible to this user.
    func getPlaylistSharing(playlistId: String) async throws -> PlaylistSharing {
        try JSONDecoder().decode(PlaylistSharing.self, from: await request(path: "/Playlists/\(playlistId)"))
    }

    /// The list's entries as this user may see them (parental limits apply).
    func getPlaylistEntries(playlistId: String) async throws -> [BaseItemDto] {
        guard let userId else { throw JellyfinError.notConfigured }
        let data = try await request(path: "/Playlists/\(playlistId)/Items", queryItems: [
            URLQueryItem(name: "userId", value: userId),
            URLQueryItem(name: "Fields", value: Self.listEntryFields),
            URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Thumb")
        ])
        return try JSONDecoder().decode(LooseItemsResponse.self, from: data).items
    }

    /// Items by id with what a poster card needs (series cards on lists).
    func getItemsForCards(itemIds: [String]) async throws -> [BaseItemDto] {
        guard let userId else { throw JellyfinError.notConfigured }
        guard !itemIds.isEmpty else { return [] }
        let data = try await request(path: "/Users/\(userId)/Items", queryItems: [
            URLQueryItem(name: "Ids", value: itemIds.joined(separator: ",")),
            URLQueryItem(name: "Fields", value: Self.listEntryFields),
            URLQueryItem(name: "EnableImageTypes", value: "Primary,Backdrop,Thumb")
        ])
        return try JSONDecoder().decode(LooseItemsResponse.self, from: data).items
    }

    /// This user's own entry on a list. The owner gets 200 with CanEdit even
    /// when the list's Shares are empty; anyone else gets 403 or 404.
    func getPlaylistUser(playlistId: String, userId: String) async throws -> PlaylistShare {
        try JSONDecoder().decode(PlaylistShare.self, from: await request(path: "/Playlists/\(playlistId)/Users/\(userId)"))
    }

    /// The SashimiLists plugin's owners for these lists, keyed by list id.
    /// Only lists this user can see are in it. A 404 means no plugin.
    func getListOwners(playlistIds: [String]) async throws -> [String: ListOwner] {
        guard !playlistIds.isEmpty else { return [:] }
        let data = try await request(path: "/SashimiLists/Owners", queryItems: [
            URLQueryItem(name: "ids", value: playlistIds.joined(separator: ","))
        ])
        return try JSONDecoder().decode([String: ListOwner].self, from: data)
    }

    /// One list's owner from the SashimiLists plugin. A 404 means no plugin,
    /// or a list this user cannot see.
    func getListOwner(playlistId: String) async throws -> ListOwner {
        try JSONDecoder().decode(ListOwner.self, from: await request(path: "/SashimiLists/Playlists/\(playlistId)/Owner"))
    }

    // MARK: Watchlist

    /// The user's Watchlist. A 404 means no plugin, or one older than 0.2.0.
    func getWatchlist() async throws -> WatchlistResponse {
        try WatchlistJSON.decoder().decode(WatchlistResponse.self, from: await request(path: "/SashimiLists/Watchlist"))
    }

    func addToWatchlist(_ entry: NewWatchlistEntry) async throws -> WatchlistAddResponse {
        let data = try await request(
            path: "/SashimiLists/Watchlist/Items", method: "POST", body: WatchlistJSON.encoder().encode(entry))
        return try WatchlistJSON.decoder().decode(WatchlistAddResponse.self, from: data)
    }

    func removeFromWatchlist(entryId: String) async throws {
        _ = try await request(path: "/SashimiLists/Watchlist/Items/\(entryId)", method: "DELETE")
    }

    // MARK: Watchlist v2 (plugin 0.3.0; a 404 means an older plugin)

    /// ＋ Add's search: "On your server" and "Not on server" results.
    func searchWatchlist(query: String) async throws -> WatchlistSearchResponse {
        let data = try await request(path: "/SashimiLists/Watchlist/Search", queryItems: [
            URLQueryItem(name: "q", value: query)
        ])
        return try WatchlistJSON.decoder().decode(WatchlistSearchResponse.self, from: data)
    }

    /// A title the server doesn't have, from its metadata providers. Every id
    /// known is sent; a 404 also means no provider knows the title.
    func getWatchlistTitleDetails(kind: WatchlistKind, ids: WatchlistIds) async throws -> WatchlistTitleDetails {
        var query = [URLQueryItem(name: "type", value: kind == .movie ? "movie" : "series")]
        if let tmdb = ids.tmdb { query.append(URLQueryItem(name: "tmdbId", value: tmdb)) }
        if let tvdb = ids.tvdb { query.append(URLQueryItem(name: "tvdbId", value: tvdb)) }
        if let imdb = ids.imdb { query.append(URLQueryItem(name: "imdbId", value: imdb)) }
        let data = try await request(path: "/SashimiLists/Watchlist/Details", queryItems: query)
        return try WatchlistJSON.decoder().decode(WatchlistTitleDetails.self, from: data)
    }

    /// The viewer's Wrapped. A 404 means a server without the Wrapped release.
    /// With no year the server picks the current one; a year from `pastYears`
    /// asks for that earlier year.
    func getWrapped(timeZone: String, year: Int? = nil) async throws -> Wrapped {
        // A literal '+' in a query value reaches ASP.NET as a space, so "Etc/GMT+7"
        // would arrive as "Etc/GMT 7". Encode the value here, for this call only.
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=#")
        let encoded = timeZone.addingPercentEncoding(withAllowedCharacters: allowed) ?? timeZone
        var query = [URLQueryItem(name: "tz", value: encoded)]
        if let year { query.append(URLQueryItem(name: "year", value: String(year))) }
        let data = try await request(path: "/SashimiLists/Wrapped", percentEncodedQueryItems: query)
        return try JSONDecoder().decode(Wrapped.self, from: data)
    }

    /// Server-wide settings for the apps (the Requests address).
    func getSashimiListsConfig() async throws -> SashimiListsConfig {
        try WatchlistJSON.decoder().decode(SashimiListsConfig.self, from: await request(path: "/SashimiLists/Config"))
    }

    /// Links a Plex account. The token goes in the body only; it is never
    /// logged, stored or put in an error.
    func linkWatchlistPlex(token: String, replace: Bool) async throws -> PlexLinkResult {
        struct Body: Encodable {
            let token: String
            let replace: Bool
        }
        struct Conflict: Decodable {
            let username: String
            let newUsername: String?
        }
        let (status, data) = try await requestReturningStatus(
            path: "/SashimiLists/Watchlist/Plex", method: "POST",
            body: WatchlistJSON.encoder().encode(Body(token: token, replace: replace)),
            allowing: [409, 422], allowingServerErrors: true)
        let decoder = WatchlistJSON.decoder()
        switch status {
        case 200...299:
            return .linked(try decoder.decode(PlexLink.self, from: data))
        case 422:
            return .rejected
        case 409:
            let conflict = try decoder.decode(Conflict.self, from: data)
            return .conflict(currentUsername: conflict.username, newUsername: conflict.newUsername)
        case 500...599:
            // The plugin couldn't reach plex.tv; says nothing about the token.
            return .plexUnreachable
        default:
            throw JellyfinError.httpError(statusCode: status)
        }
    }

    func unlinkWatchlistPlex() async throws {
        _ = try await request(path: "/SashimiLists/Watchlist/Plex", method: "DELETE")
    }

    func dismissWatchlistCard() async throws {
        _ = try await request(path: "/SashimiLists/Watchlist/DismissCard", method: "POST")
    }

    func createPlaylist(name: String, itemIds: [String], isPublic: Bool) async throws -> String {
        guard let userId else { throw JellyfinError.notConfigured }
        let body = try listBody([
            "Name": name, "Ids": itemIds, "UserId": userId, "MediaType": "Video", "IsPublic": isPublic
        ])
        let data = try await request(path: "/Playlists", method: "POST", body: body)
        return try JSONDecoder().decode(PlaylistCreationResult.self, from: data).id
    }

    func sharePlaylist(playlistId: String, userId: String, canEdit: Bool) async throws {
        _ = try await request(
            path: "/Playlists/\(playlistId)/Users/\(userId)",
            method: "POST",
            body: try listBody(["CanEdit": canEdit])
        )
    }

    func addToPlaylist(playlistId: String, itemIds: [String]) async throws {
        guard let userId else { throw JellyfinError.notConfigured }
        _ = try await request(path: "/Playlists/\(playlistId)/Items", method: "POST", queryItems: [
            URLQueryItem(name: "ids", value: itemIds.joined(separator: ",")),
            URLQueryItem(name: "userId", value: userId)
        ])
    }

    func removeFromPlaylist(playlistId: String, entryIds: [String]) async throws {
        _ = try await request(path: "/Playlists/\(playlistId)/Items", method: "DELETE", queryItems: [
            URLQueryItem(name: "entryIds", value: entryIds.joined(separator: ","))
        ])
    }

    func movePlaylistEntry(playlistId: String, entryId: String, to index: Int) async throws {
        _ = try await request(path: "/Playlists/\(playlistId)/Items/\(entryId)/Move/\(index)", method: "POST")
    }

    // Rename, or switch between public and private. Nil leaves it as it is.
    // swiftlint:disable:next discouraged_optional_boolean
    func updatePlaylist(playlistId: String, name: String?, isPublic: Bool?) async throws {
        var object: [String: Any] = [:]
        if let name { object["Name"] = name }
        if let isPublic { object["IsPublic"] = isPublic }
        _ = try await request(path: "/Playlists/\(playlistId)", method: "POST", body: try listBody(object))
    }

    /// Every user on the server, for creator names. Any user may read it.
    func getUsers() async throws -> [UserDto] {
        try JSONDecoder().decode([UserDto].self, from: await request(path: "/Users"))
    }

    /// This user's DisplayPreferences entry, raw, so a save can keep its keys.
    func getDisplayPreferences(id: String, client: String) async throws -> Data {
        guard let userId else { throw JellyfinError.notConfigured }
        return try await request(path: "/DisplayPreferences/\(id)", queryItems: [
            URLQueryItem(name: "userId", value: userId),
            URLQueryItem(name: "client", value: client)
        ])
    }

    func saveDisplayPreferences(id: String, client: String, body: Data) async throws {
        guard let userId else { throw JellyfinError.notConfigured }
        _ = try await request(path: "/DisplayPreferences/\(id)", method: "POST", queryItems: [
            URLQueryItem(name: "userId", value: userId),
            URLQueryItem(name: "client", value: client)
        ], body: body)
    }

    // MARK: - Channel management (admin)

    /// The user in full, including the policy that says whether they
    /// administer the server.
    func getUser(userId: String) async throws -> UserDto {
        let data = try await request(path: "/Users/\(userId)")
        return try JSONDecoder().decode(UserDto.self, from: data)
    }

    /// One management call. The plugin explains a refusal in a ProblemDetails
    /// `detail` ("A channel needs a name", "… comes from a rule"), which is
    /// worth more to an admin than a status code, so it is surfaced.
    private func manage<Body: Encodable>(
        _ path: String,
        method: String = "GET",
        queryItems: [URLQueryItem]? = nil,
        body: Body? = String?.none
    ) async throws -> Data {
        try await request(
            path: path,
            method: method,
            queryItems: queryItems,
            body: try body.map { try JSONEncoder().encode($0) },
            surfacesProblemDetails: true
        )
    }

    func getManagedChannels() async throws -> [ManagedChannel] {
        try JSONDecoder().decode([ManagedChannel].self, from: await manage("/VirtualChannels/Manage"))
    }

    func getChannelMembership(itemId: String) async throws -> [ChannelMembership] {
        let data = try await manage(
            "/VirtualChannels/Manage/Membership",
            queryItems: [URLQueryItem(name: "itemId", value: itemId)]
        )
        return try JSONDecoder().decode([ChannelMembership].self, from: data)
    }

    func getChannelLogoKeys() async throws -> [String] {
        try JSONDecoder().decode([String].self, from: await manage("/VirtualChannels/Logos"))
    }

    func createManagedChannel(_ body: CreateManagedChannelRequest) async throws -> ManagedChannel {
        let data = try await manage("/VirtualChannels/Manage", method: "POST", body: body)
        return try JSONDecoder().decode(ManagedChannel.self, from: data)
    }

    func updateManagedChannel(channelId: String, _ body: UpdateManagedChannelRequest) async throws -> ManagedChannel {
        let data = try await manage("/VirtualChannels/Manage/\(channelId)", method: "PATCH", body: body)
        return try JSONDecoder().decode(ManagedChannel.self, from: data)
    }

    func deleteManagedChannel(channelId: String) async throws {
        _ = try await manage("/VirtualChannels/Manage/\(channelId)", method: "DELETE")
    }

    func addItemToChannel(channelId: String, itemId: String, daypartIndex: Int?) async throws -> ManagedChannel {
        let data = try await manage(
            "/VirtualChannels/Manage/\(channelId)/Items",
            method: "POST",
            body: AddChannelItemRequest(itemId: itemId, daypartIndex: daypartIndex)
        )
        return try JSONDecoder().decode(ManagedChannel.self, from: data)
    }

    /// For a film the plugin ignores `daypartIndex` (the managed collection
    /// belongs to the whole channel); for a series, nil removes it from every
    /// daypart.
    func removeItemFromChannel(channelId: String, itemId: String, daypartIndex: Int?) async throws -> ManagedChannel {
        let data = try await manage(
            "/VirtualChannels/Manage/\(channelId)/Items/\(itemId)",
            method: "DELETE",
            queryItems: daypartIndex.map { [URLQueryItem(name: "daypartIndex", value: String($0))] }
        )
        return try JSONDecoder().decode(ManagedChannel.self, from: data)
    }

    /// Intro Skipper plugin ≤ 11: `/Episode/{itemId}/IntroSkipperSegments`
    /// Response: {"Introduction": {"Start": 0, "End": 90}, "Credits": {"Start": 1200, "End": 1300}}
    /// A 404 means the route is gone (plugin 12+ or not installed) — that is
    /// "no segments", not an error.
    private func legacyIntroSkipperSegments(itemId: String) async throws -> [MediaSegmentDto] {
        let data: Data
        do {
            data = try await request(path: "/Episode/\(itemId)/IntroSkipperSegments")
        } catch JellyfinError.httpError(let statusCode) where statusCode == 404 {
            return []
        }

        let segmentsDict = try JSONDecoder().decode([String: IntroSkipperSegment].self, from: data)

        return segmentsDict.compactMap { key, segment in
            let segmentType = MediaSegmentType(rawValue: key) ?? .unknown
            return MediaSegmentDto(
                id: "\(itemId)-\(key)",
                type: segmentType,
                startSeconds: segment.start,
                endSeconds: segment.end
            )
        }
    }
}

private let multiServerMediaLogger = Logger(
    subsystem: "com.mondominator.sashimi",
    category: "MultiServerMedia"
)

/// Searches every saved server concurrently. Each server owns its own Jellyfin
/// client because item IDs and access tokens are server-scoped.
enum MultiServerSearchService {
    struct SearchResult: Sendable {
        let results: [ServerMediaResult]
        let failedServerCount: Int

        var hasServerFailures: Bool {
            failedServerCount > 0
        }
    }

    static func search(query: String, limit: Int = 50) async -> [ServerMediaResult] {
        await searchWithStatus(query: query, limit: limit).results
    }

    /// Jellyfin servers only: cross-server search is Jellyfin-only in v1, so
    /// a saved Plex server is never asked. `servers` and `tokenProvider` are
    /// for tests; the app reads the saved servers and their tokens.
    static func searchWithStatus(
        query: String,
        limit: Int = 50,
        servers suppliedServers: [ServerConfig]? = nil,
        tokenProvider: (@Sendable (ServerConfig) async -> String?)? = nil
    ) async -> SearchResult {
        let saved: [ServerConfig]
        if let suppliedServers {
            saved = suppliedServers
        } else {
            saved = await MainActor.run { SessionManager.shared.servers }
        }
        let servers = saved.filter { $0.kind == .jellyfin }

        let responses = await withTaskGroup(of: ServerSearchResponse.self, returning: [ServerSearchResponse].self) { group in
            for (position, server) in servers.enumerated() {
                let token: String?
                if let tokenProvider {
                    token = await tokenProvider(server)
                } else {
                    token = await MainActor.run {
                        SessionManager.shared.token(for: server)
                    }
                }
                guard let token else {
                    multiServerMediaLogger.debug(
                        "Search skipped for server without a saved session: \(server.url.host ?? "unknown", privacy: .private(mask: .hash))"
                    )
                    continue
                }

                group.addTask {
                    // The server's one scoped client, shared (#999).
                    let client = ScopedJellyfinClients.client(
                        serverID: server.id, url: server.url, token: token, userId: server.userId, deviceId: server.sentDeviceId)

                    do {
                        let items = try await client.search(query: query, limit: limit)
                        return ServerSearchResponse(
                            position: position,
                            results: items.map {
                                ServerMediaResult(
                                    item: $0,
                                    serverID: server.id,
                                    serverName: server.displayName,
                                    serverURL: server.url
                                )
                            },
                            succeeded: true
                        )
                    } catch is CancellationError {
                        return ServerSearchResponse(position: position, results: [], succeeded: false)
                    } catch {
                        multiServerMediaLogger.error(
                            "Search failed on \(server.url.host ?? "unknown", privacy: .private(mask: .hash)): \(error.localizedDescription, privacy: .private)"
                        )
                        return ServerSearchResponse(position: position, results: [], succeeded: false)
                    }
                }
            }

            var responses: [ServerSearchResponse] = []
            for await response in group {
                responses.append(response)
            }
            // Saved-server order, not whichever server answered first: search
            // cards and the first copy of a title must not change between runs.
            return responses.sorted { $0.position < $1.position }
        }

        return SearchResult(
            results: responses.flatMap(\.results),
            failedServerCount: responses.count(where: { !$0.succeeded })
        )
    }

    private struct ServerSearchResponse: Sendable {
        let position: Int
        let results: [ServerMediaResult]
        let succeeded: Bool
    }
}

/// Resolves a person's server-local ID and fetches their filmography on every
/// saved server. The originating server can use the ID Jellyfin already sent
/// with the open detail page; all other servers resolve the person by name.
protocol PeopleFilmographyClient: Sendable {
    func searchPeople(named name: String, limit: Int) async throws -> [PersonInfo]
    func getPersonMedia(personId: String, pageSize: Int) async throws -> [BaseItemDto]
}

extension JellyfinClient: PeopleFilmographyClient {}

enum MultiServerPeopleError: LocalizedError, Equatable {
    case noAvailableServerSessions
    case allServersFailed

    var errorDescription: String? {
        switch self {
        case .noAvailableServerSessions, .allServersFailed:
            return String(localized: "No connected server could load this person's filmography.")
        }
    }
}

struct MultiServerPeopleServerResult {
    let items: [ServerMediaResult]
    let succeeded: Bool
}

enum MultiServerPeopleService {
    typealias TokenProvider = @Sendable (ServerConfig) async -> String?
    typealias ClientFactory = @Sendable (ServerConfig, String) async -> any PeopleFilmographyClient

    private struct FilmographyRequest {
        let server: ServerConfig
        let token: String
        let person: PersonInfo
        let originatingServerID: String?
        let pageSize: Int
        let clientFactory: ClientFactory
    }

    // The production path and its injectable test seams intentionally stay
    // together so token/session accounting cannot diverge from aggregation.
    // swiftlint:disable:next function_body_length
    static func search(
        person: PersonInfo,
        originatingServerID: String?,
        pageSize: Int = 100,
        servers suppliedServers: [ServerConfig]? = nil,
        tokenProvider suppliedTokenProvider: TokenProvider? = nil,
        clientFactory suppliedClientFactory: ClientFactory? = nil
    ) async throws -> [ServerMediaResult] {
        try Task.checkCancellation()
        let saved: [ServerConfig]
        if let suppliedServers {
            saved = suppliedServers
        } else {
            saved = await MainActor.run { SessionManager.shared.servers }
        }
        // Person pages are Jellyfin-only in v1: a Plex server is never asked.
        let servers = saved.filter { $0.kind == .jellyfin }
        let tokenProvider = suppliedTokenProvider ?? { server in
            await MainActor.run {
                SessionManager.shared.token(for: server)
            }
        }
        let clientFactory = suppliedClientFactory ?? { server, token in
            // The server's one scoped client, shared (#999).
            ScopedJellyfinClients.client(
                serverID: server.id, url: server.url, token: token, userId: server.userId, deviceId: server.sentDeviceId)
        }
        var attemptedServerCount = 0

        let responses = await withTaskGroup(
            of: MultiServerPeopleServerResult.self,
            returning: [MultiServerPeopleServerResult].self
        ) { group in
            for server in servers {
                let token = await tokenProvider(server)
                guard let token else {
                    multiServerMediaLogger.debug(
                        "Filmography skipped for server without a saved session: \(server.url.host ?? "unknown", privacy: .private(mask: .hash))"
                    )
                    continue
                }
                attemptedServerCount += 1

                group.addTask {
                    do {
                        return MultiServerPeopleServerResult(
                            items: try await loadFilmography(FilmographyRequest(
                                server: server,
                                token: token,
                                person: person,
                                originatingServerID: originatingServerID,
                                pageSize: pageSize,
                                clientFactory: clientFactory
                            )),
                            succeeded: true
                        )
                    } catch is CancellationError {
                        return MultiServerPeopleServerResult(items: [], succeeded: false)
                    } catch {
                        multiServerMediaLogger.error(
                            "Filmography failed on \(server.url.host ?? "unknown", privacy: .private(mask: .hash)): \(error.localizedDescription, privacy: .private)"
                        )
                        return MultiServerPeopleServerResult(items: [], succeeded: false)
                    }
                }
            }

            return await group.reduce(into: []) { results, response in
                results.append(response)
            }
        }

        try Task.checkCancellation()
        return try aggregateFilmographyResults(
            responses,
            attemptedServerCount: attemptedServerCount
        )
    }

    /// Keeps partial successes visible while making an all-server outage a
    /// real error instead of a misleading empty filmography.
    static func aggregateFilmographyResults(
        _ responses: [MultiServerPeopleServerResult],
        attemptedServerCount: Int
    ) throws -> [ServerMediaResult] {
        guard attemptedServerCount > 0 else {
            throw MultiServerPeopleError.noAvailableServerSessions
        }
        guard responses.contains(where: \.succeeded) else {
            throw MultiServerPeopleError.allServersFailed
        }
        return responses.flatMap(\.items)
    }

    private static func loadFilmography(_ request: FilmographyRequest) async throws -> [ServerMediaResult] {
        let client = await request.clientFactory(request.server, request.token)

        let serverPersonID: String?
        if request.server.id == request.originatingServerID {
            serverPersonID = request.person.id
        } else {
            let candidates = try await client.searchPeople(named: request.person.name, limit: 20)
            serverPersonID = candidates.first {
                $0.matchingNameKey == request.person.matchingNameKey
            }?.id
        }

        guard let serverPersonID else {
            multiServerMediaLogger.debug(
                "Filmography person not found on \(request.server.url.host ?? "unknown", privacy: .private(mask: .hash))"
            )
            return []
        }

        let items = try await client.getPersonMedia(
            personId: serverPersonID,
            pageSize: request.pageSize
        )
        multiServerMediaLogger.debug(
            "Filmography loaded from \(request.server.url.host ?? "unknown", privacy: .private(mask: .hash)): \(items.count, privacy: .public) titles"
        )

        return items.map {
            ServerMediaResult(
                item: $0,
                serverID: request.server.id,
                serverName: request.server.displayName,
                serverURL: request.server.url
            )
        }
    }
}

enum JellyfinError: LocalizedError {
    case notConfigured
    case invalidResponse
    case invalidURL
    case httpError(statusCode: Int)
    case decodingError
    case invalidCredentials
    /// A 403 at sign-in: the account is limited to other devices, disabled, at
    /// its session limit… The server doesn't say which.
    case signInNotAllowed
    case sessionExpired
    case networkError(Error)
    case nonPlayableItem(ItemType)
    /// A non-2xx answer whose ProblemDetails body explained itself. Only
    /// requests that opt in (`surfacesProblemDetails`) produce it, so every
    /// existing `httpError` match is unaffected.
    case serverMessage(statusCode: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .serverMessage(_, let message):
            return message
        case .notConfigured:
            return String(localized: "Not connected to a server. Please sign in.")
        case .nonPlayableItem(let type):
            return NamedSentence.cantPlay(type)
        case .invalidResponse:
            return String(localized: "The server returned an unexpected response. Try again.")
        case .invalidURL:
            return String(localized: "Could not connect to the server. Check server address.")
        case .httpError(let code):
            switch code {
            case 401:
                return String(localized: "Session expired. Please sign in again.")
            case 403:
                return String(localized: "The server denied access to this request.")
            case 404:
                return String(localized: "Content not found. It may have been removed.")
            case 500...599:
                return String(localized: "Server is having issues. Try again later.")
            default:
                return String(localized: "Something went wrong. Please try again.")
            }
        case .decodingError:
            return String(localized: "Could not load content. Try again.")
        case .invalidCredentials:
            return String(localized: "Incorrect username or password.")
        case .signInNotAllowed:
            return SignInFailure.notAllowed.message
        case .sessionExpired:
            return String(localized: "Session expired. Please sign in again.")
        case .networkError(let underlying):
            // What actually failed: a rejected certificate or an unknown host
            // used to read "No internet connection" too (#999).
            return TransportFailure.classify(underlying).message
        }
    }
}

// MARK: - Subtitles (MediaServerClient)

extension JellyfinClient {
    /// The request for one sideloaded subtitle track: the VTT stream under
    /// the item itself (Jellyfin ignores the media source here) with the
    /// client's `Authorization` header, never a token in the URL. Nil
    /// without a server or token.
    func subtitleRequest(itemId: String, mediaSourceId: String?, subtitleIndex: Int) -> URLRequest? {
        guard let serverURL, let accessToken else { return nil }
        return Self.subtitleRequest(
            serverURL: serverURL, accessToken: accessToken, deviceId: deviceId, itemId: itemId, subtitleIndex: subtitleIndex)
    }

    /// The one builder of that request, for a known server and token.
    /// `SubtitleManager` uses it for the credential it resolves itself, so a
    /// subtitle load never has to construct a client (and its URLSessions).
    nonisolated static func subtitleRequest(
        serverURL: URL, accessToken: String, deviceId: String, itemId: String, subtitleIndex: Int
    ) -> URLRequest {
        let url = serverURL
            .appendingPathComponent("Videos/\(itemId)/\(itemId)/Subtitles/\(subtitleIndex)/Stream.vtt")
        var request = URLRequest(url: url)
        request.setValue(authorizationHeader(token: accessToken, deviceId: deviceId), forHTTPHeaderField: "Authorization")
        return request
    }
}

// MARK: - Track picks (PlayerServerClient)

extension JellyfinClient {
    /// Nothing to send: Jellyfin keeps no per-part pick. The pick travels in
    /// the next PlaybackInfo request through the session preference and
    /// `PlaybackTrackMemory`, as it does for AVPlayer.
    func storeTrackPicks(_ tracks: StreamTrackRequest, itemId: String) async {}
}

// MARK: - Trickplay (PlayerServerClient)

extension JellyfinClient {
    /// One trickplay sheet, `/Videos/{id}/Trickplay/{width}/{index}.jpg`,
    /// authorized with the same `Authorization: MediaBrowser …` header as
    /// every other client request, never a token in the URL. Jellyfin 12
    /// answers the legacy `X-Emby-Token` header with 401 on this route.
    /// Nil without a server or token.
    func trickplayTileRequest(itemId: String, mediaSourceId: String, width: Int, sheetIndex: Int) -> URLRequest? {
        guard let serverURL, accessToken != nil else { return nil }
        var components = URLComponents(
            url: serverURL.appendingPathComponent("Videos/\(itemId)/Trickplay/\(width)/\(sheetIndex).jpg"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "MediaSourceId", value: mediaSourceId)]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        return request
    }
}
