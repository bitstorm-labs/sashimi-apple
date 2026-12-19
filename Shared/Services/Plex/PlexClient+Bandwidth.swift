import Foundation

/// Auto quality on Plex: the link to the server is measured the way it is on
/// Jellyfin (`ServerBandwidth`), and Auto asks for the cap that measurement
/// gives.
///
/// Plex has no BitrateTest route, so the timed download is a ranged read of
/// a real library file: the first movie or episode part big enough to fill
/// the probe's sample. Reading a file starts no Plex playback session and
/// marks nothing watched. A real server answers the read with 206.
extension PlexClient {
    /// The smallest file the probe reads. A file smaller than this can end
    /// inside the probe's warm-up, and a short read times the ramp, not the link.
    static let probePartMinimumBytes = 16_000_000
    /// How many items of each section the probe looks through for one. Five
    /// often held no file big enough in a library of short clips, and the
    /// probe then found nothing at all (#998).
    static let probeListingSize = 20
    /// The most the read asks for, the same upper bound Jellyfin's BitrateTest
    /// request sends. The probe stops at its own byte and time caps long
    /// before a fast link gets here.
    static let probeRequestBytes = 50_000_000

    /// A library file the probe can read: its `/library/parts/…` key and size.
    struct ProbePart: Equatable, Sendable {
        let key: String
        let size: Int
    }

    /// The listings that hold playable files: each movie section's movies
    /// (`type=1`) and each show section's episodes (`type=4`), in section
    /// order, then each music section's tracks (`type=10`). Music comes last:
    /// its files are small, so it is only read when nothing else is there.
    static func probeListings(sections: [PlexDirectory]) -> [(path: String, type: String)] {
        let video: [(path: String, type: String)] = sections.compactMap { section in
            guard let key = section.key, !key.isEmpty else { return nil }
            switch section.type {
            case "movie": return ("/library/sections/\(key)/all", "1")
            case "show": return ("/library/sections/\(key)/all", "4")
            default: return nil
            }
        }
        let music: [(path: String, type: String)] = sections.compactMap { section in
            guard let key = section.key, !key.isEmpty, section.type == "artist" else { return nil }
            return ("/library/sections/\(key)/all", "10")
        }
        return video + music
    }

    /// The first part in `items` with a server path and at least
    /// `probePartMinimumBytes` bytes.
    static func probePart(in items: [PlexMetadata]) -> ProbePart? {
        for item in items {
            for media in item.media ?? [] {
                for part in media.parts ?? [] {
                    guard let key = part.key, key.hasPrefix("/"),
                          let size = part.size, size >= probePartMinimumBytes else { continue }
                    return ProbePart(key: key, size: size)
                }
            }
        }
        return nil
    }

    /// The largest part in `items` with a server path that is still big
    /// enough to time whole (`SustainedBandwidthProbe.minimumWholeTransferBytes`).
    /// The fallback when no file reaches `probePartMinimumBytes`: a short read
    /// times some of the ramp, so it can only under-read the link, which is
    /// still a measurement where the alternative was none for the session.
    static func fallbackProbePart(in items: [PlexMetadata]) -> ProbePart? {
        var best: ProbePart?
        for item in items {
            for media in item.media ?? [] {
                for part in media.parts ?? [] {
                    guard let key = part.key, key.hasPrefix("/"), let size = part.size,
                          size >= SustainedBandwidthProbe.minimumWholeTransferBytes,
                          size > (best?.size ?? 0) else { continue }
                    best = ProbePart(key: key, size: size)
                }
            }
        }
        return best
    }

    /// The read's `Range`: the file's first `probeRequestBytes`, or all of a
    /// smaller file.
    static func probeRange(partSize: Int) -> String {
        "bytes=0-\(min(partSize, probeRequestBytes) - 1)"
    }

    /// The ranged GET of `part`, the token in a header like every other
    /// request. Never logged.
    func probeRequest(for part: ProbePart) -> URLRequest? {
        guard let url = url(part.key) else { return nil }
        var request = authorizedRequest(url)
        request.setValue(Self.probeRange(partSize: part.size), forHTTPHeaderField: "Range")
        request.timeoutInterval = 20
        return request
    }

    /// Looks through the movie and show sections for a file to read.
    func findProbePart() async -> ProbePart? {
        guard let sections = try? await fetch("/library/sections").directories else { return nil }
        var fallback: ProbePart?
        for listing in Self.probeListings(sections: sections) {
            guard let container = try? await fetch(
                listing.path, query: [URLQueryItem(name: "type", value: listing.type)],
                start: 0, size: Self.probeListingSize
            ) else { continue }
            let items = container.metadata ?? []
            if let part = Self.probePart(in: items) { return part }
            if let smaller = Self.fallbackProbePart(in: items), smaller.size > (fallback?.size ?? 0) {
                fallback = smaller
            }
        }
        return fallback
    }

    /// One timed ranged read, sized and timed like Jellyfin's probe.
    private func timeRangedRead() async -> SustainedBandwidthProbe.Outcome {
        guard let part = await findProbePart(), let request = probeRequest(for: part) else {
            logger.info("Plex bandwidth probe found no library file to read")
            return SustainedBandwidthProbe.Outcome(bitsPerSecond: nil, bytesReceived: 0)
        }
        let probe = SustainedBandwidthProbe(authDelegate: nil, protocolClasses: PlexHTTP.testURLProtocolClasses)
        return await probe.run(request: request)
    }

    // MARK: - PlayerServerClient

    /// This server's bandwidth at the connection in use. A repoint is a new
    /// link, with a measurement of its own.
    var bandwidth: ServerBandwidth {
        ServerBandwidth(store: bandwidthStore, serverURL: baseURL, isLocalServer: Self.isLocalAddress(baseURL))
    }

    var bandwidthStatus: JellyfinClient.BandwidthStatus {
        bandwidth.status
    }

    /// The cap Auto asks for (`ServerBandwidth.autoBitrateCap`).
    var autoBitrateCap: Int {
        bandwidth.autoBitrateCap
    }

    /// Starts a probe round against the connection in use.
    func startBandwidthMeasurement() {
        bandwidth.startMeasuring(logger: logger) { [self] _ in
            await self.timeRangedRead()
        }
    }

    func startBandwidthMeasurementIfNeverRun() {
        guard bandwidth.hasNeverProbed else { return }
        startBandwidthMeasurement()
    }

    /// Auto's cap for a stream request. A measurement over an hour old
    /// starts a background re-probe but still serves this request.
    func autoCapForRequest() -> Int {
        if bandwidth.isStale {
            logger.info("Bandwidth measurement stale (>1h); re-probing in background")
            startBandwidthMeasurement()
        }
        return autoBitrateCap
    }

    func waitForBandwidthMeasurement(upTo timeout: Duration) async {
        await bandwidth.waitForMeasurement(upTo: timeout)
    }

    func waitForAnyBandwidthMeasurement(upTo timeout: Duration) async {
        await bandwidth.waitForAnyMeasurement(upTo: timeout)
    }

    func recordSustainedThroughput(bitsPerSecond: Double, bytesTransferred: Int64) async {
        bandwidth.recordSustained(bitsPerSecond: bitsPerSecond, bytesTransferred: bytesTransferred)
    }
}
