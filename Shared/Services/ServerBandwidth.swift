import Foundation
import os

/// One server's Auto-quality bandwidth, kept the same way for every server
/// kind: the measurement and playback's sustained readings (both in
/// `BandwidthMeasurementStore`), the Auto cap they give, and the probe round
/// that measures the link. Only the timed download differs: Jellyfin's
/// BitrateTest route, or a ranged read of a Plex library file. Both go
/// through `SustainedBandwidthProbe`, so they share its sample sizing and
/// steady-state timing.
struct ServerBandwidth: Sendable {
    /// One timed download against the server the round measures. Returns
    /// what `SustainedBandwidthProbe` read; a nil reading is a failed attempt.
    typealias Attempt = @Sendable (_ serverURL: URL) async -> SustainedBandwidthProbe.Outcome

    let store: BandwidthMeasurementStore
    /// The server as the store keys it. Nil: nothing to measure.
    let serverURL: URL?
    /// Whether the server is on the local network. Each kind decides (a Plex
    /// connection can be a `*.plex.direct` name for a LAN address).
    let isLocalServer: Bool

    /// A measurement older than this triggers a background re-probe at the
    /// next Auto playback. The link can change under a long-lived session
    /// (roaming across mesh nodes, congestion), and jellyfin-web caches its
    /// bitrate test for the same hour. The stale value still serves the
    /// current request, because a re-probe never blocks playback.
    static let maxAge: TimeInterval = 3600

    /// Retry schedule for the probe: one immediate attempt, then these
    /// delays. A single failure (a router reboot, a Wi-Fi handoff, a server
    /// still starting up) must not leave Auto guessing all session.
    static let probeBackoff: [Duration] = [.seconds(3), .seconds(15), .seconds(60)]

    /// How long after a failed round another may start. The next play asks.
    static let failedRoundRetryInterval: TimeInterval = 300

    /// The most data one round of probing (first attempt plus retries) may
    /// download. Retries only happen after a failed attempt; this keeps a link
    /// that keeps dropping mid-sample from pulling sample after sample.
    static let probeByteBudget = 50_000_000

    /// Whether another full-size probe fits in the round's data budget.
    static func probeBudgetAllowsAnotherAttempt(bytesSpent: Int) -> Bool {
        bytesSpent + SustainedBandwidthProbe.defaultMaxBytes <= probeByteBudget
    }

    /// Cellular, a hotspot or Low Data Mode, where the probe never runs.
    private var isMetered: Bool { NetworkConnectionMonitor.shared.isMetered }

    /// Measured downstream bandwidth (bits/sec) to the server over the
    /// network in use. Every measurement was taken on an unmetered network,
    /// so on a metered one there is none: a server measured on Wi-Fi was asked
    /// for a full 4K remux over cellular. It is kept for the way back.
    var measuredBitrate: Int? {
        guard !isMetered else { return nil }
        return store.measurement(for: serverURL)?.bitsPerSecond
    }

    /// The bitrate to request on "Auto": the measured bandwidth with headroom,
    /// clamped to a sane range. Until a measurement lands, the default
    /// depends on where the server is and on the device's own network, because
    /// a failed probe says nothing about the link (see
    /// PlaybackSelection.autoBitrateCap).
    var autoBitrateCap: Int {
        PlaybackSelection.autoBitrateCap(
            measuredBitrate: measuredBitrate,
            isLocalServer: isLocalServer,
            isMeteredNetwork: isMetered
        )
    }

    var status: JellyfinClient.BandwidthStatus {
        let isWired = NetworkConnectionMonitor.shared.isWired
        return JellyfinClient.BandwidthStatus(
            measuredBitrate: measuredBitrate,
            cap: autoBitrateCap,
            isLocalServer: isLocalServer,
            isWired: isWired,
            skippedOnMeteredNetwork: isMetered || store.skippedOnMeteredNetwork(for: serverURL),
            sustainedBitrate: isMetered ? nil : store.sustainedBitrate(for: serverURL, isWired: isWired)
        )
    }

    /// Whether the measurement is old enough to re-probe (`maxAge`).
    var isStale: Bool {
        guard let measuredAt = store.measurement(for: serverURL)?.measuredAt else { return false }
        return Date().timeIntervalSince(measuredAt) > Self.maxAge
    }

    /// Remembers what playback actually downloaded at from this server over
    /// the current kind of link (an access-log reading). Not on a metered
    /// network: the store tells wired from wireless only, and cellular's rate
    /// would stand in for the Wi-Fi's.
    func recordSustained(bitsPerSecond: Double, bytesTransferred: Int64) {
        guard let serverURL, !isMetered else { return }
        store.recordSustained(
            bitsPerSecond: bitsPerSecond,
            bytesTransferred: bytesTransferred,
            for: serverURL,
            isWired: NetworkConnectionMonitor.shared.isWired
        )
    }

    // MARK: - Probing

    /// Starts measuring the connection, retrying with backoff until a probe
    /// succeeds. Returns immediately; the Auto cap updates when one lands.
    /// A probe already running for this server is cancelled first.
    func startMeasuring(logger: Logger, attempt: @escaping Attempt) {
        // Begin (idempotent) interface monitoring alongside the bandwidth probe
        // so the copy-vs-transcode decision knows wired from wireless.
        NetworkConnectionMonitor.shared.start()
        guard let serverURL else { return }
        let store = store
        store.replaceProbe(for: serverURL, with: Task {
            await Self.runRound(for: serverURL, store: store, logger: logger, attempt: attempt)
        })
    }

    /// Whether a play should start a probe round: there is no measurement,
    /// and no round has run for this server in this process. A player on a
    /// server the session did not activate still gets a measurement. A round
    /// that failed is repeated, but not on every play: only after
    /// `failedRoundRetryInterval`, and never on a metered network (#1090). A
    /// round that a metered network stopped measured nothing, so it doesn't
    /// count once the network is not.
    var isRoundDue: Bool {
        guard serverURL != nil, measuredBitrate == nil else { return false }
        if store.probe(for: serverURL) == nil { return true }
        guard !isMetered else { return false }
        if store.skippedOnMeteredNetwork(for: serverURL) { return true }
        guard let failedAt = store.roundFailedAt(for: serverURL) else { return false }
        return Date().timeIntervalSince(failedAt) >= Self.failedRoundRetryInterval
    }

    /// Gives an in-flight probe a short window to land before an Auto request
    /// to a REMOTE server. Without it, pressing play within the first seconds
    /// after launch (Continue Watching is right there) started the episode on
    /// the unmeasured default. The player still raises the stream once a
    /// later measurement lands (#631), but starting at the right quality
    /// avoids a rebuild. Local servers already default high, so they never wait.
    func waitForMeasurement(upTo timeout: Duration) async {
        guard !isLocalServer else { return }
        await waitForAnyMeasurement(upTo: timeout)
    }

    /// Waits (bounded) for this server's in-flight probe, local or remote.
    /// Returns at once when there is a measurement already or no probe to
    /// wait for. The player uses this to raise a stream it had to start on
    /// an unmeasured default.
    func waitForAnyMeasurement(upTo timeout: Duration) async {
        guard measuredBitrate == nil, let probe = store.probe(for: serverURL) else { return }
        await Self.wait(for: probe, upTo: timeout)
    }

    /// Resumes when the probe finishes or the timeout passes, whichever is
    /// first, and never cancels the probe. This used to race the two in a
    /// task group, but a group joins every child before it returns and
    /// `Task.value` ignores cancellation, so the "bounded" wait lasted the
    /// whole probe round: over a minute when attempts failed (#881).
    private static func wait(for probe: Task<Void, Never>, upTo timeout: Duration) async {
        let resumeOnce = ResumeOnce()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            resumeOnce.set(continuation)
            Task {
                await probe.value
                resumeOnce.resume()
            }
            Task {
                try? await Task.sleep(for: timeout)
                resumeOnce.resume()
            }
        }
    }

    private static func runRound(
        for serverURL: URL, store: BandwidthMeasurementStore, logger: Logger, attempt: Attempt
    ) async {
        // Decide on the real interface, not the monitor's pre-update default:
        // the activation-time probe starts right after `start()`.
        await NetworkConnectionMonitor.shared.waitForFirstPath()
        guard !Task.isCancelled else { return }
        func stopOnMeteredNetwork() {
            store.setSkippedOnMeteredNetwork(true, for: serverURL)
            logger.info("Bandwidth probe skipped on a metered network; Auto uses the default cap")
        }
        if NetworkConnectionMonitor.shared.isMetered {
            // Cellular, a hotspot or Low Data Mode: never spend the viewer's
            // data on a 25 MB sample. Auto uses its metered default meanwhile
            // (`measuredBitrate`).
            stopOnMeteredNetwork()
            return
        }
        // Back from a metered network, perhaps on another Wi-Fi: the old
        // measurement must not stand in while this round runs.
        if store.skippedOnMeteredNetwork(for: serverURL) { store.clearMeasurement(for: serverURL) }
        store.setSkippedOnMeteredNetwork(false, for: serverURL)

        var bytesSpent = 0
        for delay in [Duration.zero] + probeBackoff {
            if delay > .zero {
                guard !Task.isCancelled else { return }
                guard probeBudgetAllowsAnotherAttempt(bytesSpent: bytesSpent) else {
                    store.noteRoundFailed(for: serverURL)
                    logger.warning("Bandwidth probe data budget spent (\(bytesSpent) bytes); Auto uses the default cap")
                    return
                }
                guard (try? await Task.sleep(for: delay)) != nil else { return }
                guard !NetworkConnectionMonitor.shared.isMetered else { return stopOnMeteredNetwork() }
            }
            let startedAt = Date()
            let outcome = await attempt(serverURL)
            bytesSpent += outcome.bytesReceived
            // Moved to cellular during the sample: it is neither link's speed,
            // and another would spend the viewer's data.
            guard !NetworkConnectionMonitor.shared.wasMetered(since: startedAt) else {
                if !Task.isCancelled { stopOnMeteredNetwork() }
                return
            }
            guard let bitsPerSecond = outcome.bitsPerSecond, bitsPerSecond > 0 else { continue }
            guard !Task.isCancelled else { return }
            store.record(bitsPerSecond: bitsPerSecond, for: serverURL)
            logger.info("Bandwidth probe measured \(bitsPerSecond) bps from \(outcome.bytesReceived) bytes")
            return
        }
        guard !Task.isCancelled else { return }
        store.noteRoundFailed(for: serverURL)
        logger.warning("Bandwidth probe failed after all retries; Auto uses the default cap")
    }
}

/// Resumes a continuation exactly once, from whichever caller gets there first.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    func set(_ continuation: CheckedContinuation<Void, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    func resume() {
        let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume()
    }
}
