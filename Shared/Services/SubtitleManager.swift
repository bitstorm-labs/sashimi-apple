import SwiftUI
import AVFoundation
import Combine
import os

private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "SubtitleManager")

// MARK: - Subtitle Cue

struct SubtitleCue: Identifiable {
    let id = UUID()
    let startTime: Double
    let endTime: Double
    let text: String
}

// MARK: - Subtitle Manager

@MainActor
class SubtitleManager: ObservableObject {
    @Published var currentCue: SubtitleCue?
    @Published var isLoading = false

    /// Kept in start order (the lookup below binary-searches it).
    private(set) var cues: [SubtitleCue] = [] {
        didSet {
            if !zip(cues, cues.dropFirst()).allSatisfy({ $0.startTime <= $1.startTime }) {
                cues = cues.enumerated()
                    .sorted { ($0.element.startTime, $0.offset) < ($1.element.startTime, $1.offset) }
                    .map(\.element)
            }
            prefixMaxEnd = Self.prefixMaxEnds(of: cues)
        }
    }
    /// `prefixMaxEnd[i]` is the latest end time among `cues[0...i]`, rebuilt
    /// whenever `cues` is set, so the lookup knows when to stop walking back.
    private var prefixMaxEnd: [Double] = []
    // The observer token is stored together with a strong reference to the
    // player it was created on: removeTimeObserver must be called on that
    // exact player (calling it on a different player throws
    // NSInvalidArgumentException, and letting the player dealloc with a live
    // observer throws NSInternalInconsistencyException).
    private var timeObservation: (token: Any, player: AVPlayer)?
    /// The clock of a non-AVPlayer engine (`startTracking(time:)`).
    private var engineTimeCancellable: AnyCancellable?
    /// Bumped by every load and by `clear()`. A load that comes back to a
    /// different value was overtaken (a newer track pick, the player torn
    /// down) and must not touch the cues or the loading flag, which by then
    /// belong to someone else.
    private var loadGeneration = 0

    private func beginLoad() -> Int {
        loadGeneration &+= 1
        isLoading = true
        currentCue = nil
        cues = []
        return loadGeneration
    }

    private func isCurrentLoad(_ generation: Int) -> Bool {
        generation == loadGeneration && !Task.isCancelled
    }

    /// The exit of an overtaken load: the flag is only this load's to clear
    /// when nothing newer has started (its own task was cancelled).
    private func abandonLoad(_ generation: Int) -> Bool {
        if generation == loadGeneration { isLoading = false }
        return false
    }

    /// Loads subtitles from a downloaded .vtt on disk.
    ///
    /// Offline playback has no server to fetch from, so the network path above
    /// can never work there -- downloaded subtitle files were being written and
    /// then never read by anything.
    /// - Returns: whether the file could be read.
    @discardableResult
    func loadSubtitles(fileURL: URL) async -> Bool {
        let generation = beginLoad()
        defer { if generation == loadGeneration { isLoading = false } }

        do {
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            guard isCurrentLoad(generation) else { return abandonLoad(generation) }
            // SRT from a Plex server, as it is there.
            cues = Self.parseSubtitleText(contents)
            return true
        } catch {
            logger.error("Failed to read downloaded subtitles at \(fileURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// The VTT text in a subtitle response, or nil when the server did not
    /// return one (#595).
    ///
    /// The status has to be checked: for a track it cannot convert (an image
    /// format, a broken file) Jellyfin answers 500 with an error body, and
    /// that body used to be handed to the VTT parser. It parsed to zero cues,
    /// so the track looked selected and showed nothing, with no failure
    /// anywhere.
    static func vttText(from data: Data, response: URLResponse) -> String? {
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// The request for one track, or nil when the server or its credential
    /// is unknown. The token travels in a header, never in the URL.
    ///
    /// - A saved Plex server: that server's client builds it.
    /// - A saved Jellyfin server: its own URL and scoped token (with the
    ///   legacy fallback).
    /// - No saved `serverID`: the active server. On Plex its client; on
    ///   Jellyfin the active URL and the unscoped legacy token.
    ///
    /// The Jellyfin branches resolve the credential exactly as before the
    /// seam and build through `JellyfinClient.subtitleRequest`, the same
    /// builder the client's own `subtitleRequest` uses.
    static func subtitleRequest(
        itemId: String,
        subtitleIndex: Int,
        mediaSourceId: String? = nil,
        serverID: String?,
        sessionManager: SessionManager
    ) async -> URLRequest? {
        let serverURL: URL?
        let accessToken: String?
        let deviceId: String?
        if let serverID,
           let server = sessionManager.servers.first(where: { $0.id == serverID }) {
            if server.kind == .plex {
                let client = sessionManager.makeMediaClient(for: serverID)
                return await client?.subtitleRequest(itemId: itemId, mediaSourceId: mediaSourceId, subtitleIndex: subtitleIndex)
            }
            serverURL = server.url
            accessToken = sessionManager.token(for: server)
            deviceId = server.sentDeviceId
        } else if sessionManager.activeServer?.kind == .plex {
            return await sessionManager.currentClient.subtitleRequest(
                itemId: itemId, mediaSourceId: mediaSourceId, subtitleIndex: subtitleIndex
            )
        } else {
            serverURL = sessionManager.serverURL
            accessToken = sessionManager.activeServer.flatMap { sessionManager.token(for: $0) }
            deviceId = sessionManager.activeServer?.sentDeviceId
        }
        guard let serverURL, let accessToken, let deviceId else { return nil }
        return JellyfinClient.subtitleRequest(
            serverURL: serverURL, accessToken: accessToken, deviceId: deviceId, itemId: itemId, subtitleIndex: subtitleIndex
        )
    }

    /// The session subtitle downloads go through: the app's shared one, which
    /// carries its certificate-trust policy. Tests substitute a stubbed one.
    var urlSession: () async -> URLSession = { await JellyfinClient.shared.urlSession }

    /// - Parameter sessionManager: where the server is looked up; nil means
    ///   `SessionManager.shared` (tests pass their own).
    /// - Returns: whether the server returned subtitles for the track.
    @discardableResult
    func loadSubtitles(
        itemId: String,
        subtitleIndex: Int,
        mediaSourceId: String? = nil,
        serverID: String? = nil,
        sessionManager: SessionManager? = nil
    ) async -> Bool {
        let generation = beginLoad()

        let request = await Self.subtitleRequest(
            itemId: itemId,
            subtitleIndex: subtitleIndex,
            mediaSourceId: mediaSourceId,
            serverID: serverID,
            sessionManager: sessionManager ?? .shared
        )
        guard isCurrentLoad(generation) else { return abandonLoad(generation) }
        return await loadSubtitles(request: request, itemId: itemId, subtitleIndex: subtitleIndex)
    }

    /// Loads one track from an already-built request (nil = none, a
    /// failure). `itemId`/`subtitleIndex` only name it in the log.
    @discardableResult
    func loadSubtitles(request: URLRequest?, itemId: String, subtitleIndex: Int) async -> Bool {
        let generation = beginLoad()
        guard let request else {
            isLoading = false
            return false
        }

        do {
            let session = await urlSession()
            let (data, response) = try await session.data(for: request)
            guard isCurrentLoad(generation) else { return abandonLoad(generation) }
            guard let text = Self.vttText(from: data, response: response) else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                logger.error("Subtitle request for item \(itemId, privacy: .public) index \(subtitleIndex) returned HTTP \(status)")
                isLoading = false
                return false
            }
            cues = Self.parseSubtitleText(text)
        } catch {
            guard isCurrentLoad(generation) else { return abandonLoad(generation) }
            // Subtitle loading failed — no subtitles will be shown
            logger.error("Failed to load subtitles for item \(itemId, privacy: .public) index \(subtitleIndex): \(error.localizedDescription, privacy: .public)")
            isLoading = false
            return false
        }

        isLoading = false
        return true
    }

    /// WebVTT (Jellyfin's `Stream.vtt`, downloads) or SRT (a Plex sidecar
    /// from `/library/streams/{id}` arrives as the file itself).
    static func parseSubtitleText(_ text: String) -> [SubtitleCue] {
        let head = text.drop(while: { $0 == "\u{FEFF}" || $0.isWhitespace })
        return head.hasPrefix("WEBVTT") ? parseWebVTT(text) : parseSRT(text)
    }

    /// SRT cues: the same blocks as WebVTT, but numbered and with comma
    /// decimal separators in the timestamps ("00:00:01,500").
    static func parseSRT(_ text: String) -> [SubtitleCue] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { line in line.contains("-->") ? line.replacingOccurrences(of: ",", with: ".") : line }
            .joined(separator: "\n")
        return parseWebVTT(normalized)
    }

    func clear() {
        // A load still in flight belongs to the player being cleared away.
        loadGeneration &+= 1
        isLoading = false
        stopTracking()
        cues = []
        currentCue = nil
    }

    func startTracking(player: AVPlayer) {
        // Remove any observer from the previous player FIRST — tearing down
        // after switching players would pair the old token with the new
        // player and crash (see timeObservation).
        stopTracking()

        let interval = CMTime(seconds: 0.1, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        let token = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            // The observer is registered with `queue: .main`, so this callback
            // genuinely arrives on the main actor -- assert that isolation
            // rather than hopping through `Task { @MainActor in }`, which would
            // defer every cue update by a runloop turn and let subtitles lag
            // the 0.1s tick they are driven by.
            MainActor.assumeIsolated {
                self?.updateCurrentCue(at: time.seconds)
            }
        }
        timeObservation = (token: token, player: player)
    }

    /// Follows an engine's clock (seconds) instead of an AVPlayer's: the
    /// mpv screen shows the overlay for text tracks a transcode can't carry.
    /// The publisher must deliver on the main thread (engines are
    /// `@MainActor`).
    func startTracking(time: AnyPublisher<Double, Never>) {
        stopTracking()
        engineTimeCancellable = time.sink { [weak self] seconds in
            MainActor.assumeIsolated { self?.updateCurrentCue(at: seconds) }
        }
    }

    func stopTracking() {
        if let observation = timeObservation {
            observation.player.removeTimeObserver(observation.token)
        }
        timeObservation = nil
        engineTimeCancellable = nil
    }

    deinit {
        // Safety net: the tuple holds the last strong reference to the
        // player, so dropping it with a live observer would dealloc the
        // player mid-observation and crash. Normal teardown goes through
        // clear()/stopTracking() before this ever matters.
        if let observation = timeObservation {
            observation.player.removeTimeObserver(observation.token)
        }
    }

    /// Running maximum of the cues' end times (see `prefixMaxEnd`).
    static func prefixMaxEnds(of cues: [SubtitleCue]) -> [Double] {
        var running = -Double.infinity
        return cues.map { cue in
            running = max(running, cue.endTime)
            return running
        }
    }

    /// The earliest-starting cue showing at `time`, from cues in start order.
    /// Binary search for the last cue that has started, then walk back while
    /// some earlier cue could still be showing (`prefixMaxEnd`): a long cue
    /// (a sign, a song line) stays found however many short cues start inside
    /// it, and the walk ends at once when nothing earlier is still showing.
    /// This runs every 0.1 s over thousands of cues.
    static func activeCue(at time: Double, in cues: [SubtitleCue], prefixMaxEnd: [Double]? = nil) -> SubtitleCue? {
        let maxEnds = prefixMaxEnd ?? prefixMaxEnds(of: cues)
        var low = 0
        var high = cues.count
        while low < high {
            let mid = (low + high) / 2
            if cues[mid].startTime <= time { low = mid + 1 } else { high = mid }
        }
        var found: SubtitleCue?
        var index = low - 1
        while index >= 0, maxEnds[index] > time {
            if time < cues[index].endTime { found = cues[index] }
            index -= 1
        }
        return found
    }

    private func updateCurrentCue(at time: Double) {
        let activeCue = Self.activeCue(at: time, in: cues, prefixMaxEnd: prefixMaxEnd)

        if activeCue?.id != currentCue?.id {
            currentCue = activeCue
        }
    }

    static func parseWebVTT(_ content: String) -> [SubtitleCue] {
        var result: [SubtitleCue] = []
        let lines = content.components(separatedBy: .newlines)

        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)

            // Look for timestamp line (contains "-->")
            if line.contains("-->") {
                let times = parseTimestampLine(line)
                if let (start, end) = times {
                    // Collect text lines until empty line
                    var textLines: [String] = []
                    i += 1
                    while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                        let textLine = lines[i]
                            .trimmingCharacters(in: .whitespaces)
                            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                            // ASS/SSA override blocks ride along when SRT subs
                            // with embedded styling get converted to VTT (e.g.
                            // "{\an8}" = position top-center) — Jellyfin passes
                            // them through verbatim and they rendered as literal
                            // text at the start of lines. Strip any "{\...}".
                            .replacingOccurrences(of: "\\{\\\\[^}]*\\}", with: "", options: .regularExpression)
                            .trimmingCharacters(in: .whitespaces)
                        if !textLine.isEmpty {
                            textLines.append(textLine)
                        }
                        i += 1
                    }

                    if !textLines.isEmpty {
                        result.append(SubtitleCue(
                            startTime: start,
                            endTime: end,
                            text: textLines.joined(separator: "\n")
                        ))
                    }
                }
            }
            i += 1
        }

        return result
    }

    private static func parseTimestampLine(_ line: String) -> (Double, Double)? {
        // Format: "00:00:02.294 --> 00:00:04.046 region:subtitle line:90%"
        let parts = line.components(separatedBy: "-->")
        guard parts.count >= 2 else { return nil }

        let startStr = parts[0].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? ""
        let endStr = parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? ""

        guard let start = parseTimestamp(startStr),
              let end = parseTimestamp(endStr) else { return nil }

        return (start, end)
    }

    private static func parseTimestamp(_ str: String) -> Double? {
        // Format: "00:00:02.294" or "00:02.294"
        let parts = str.components(separatedBy: ":")
        guard parts.count >= 2 else { return nil }

        var seconds: Double = 0

        if parts.count == 3 {
            // HH:MM:SS.mmm
            seconds += (Double(parts[0]) ?? 0) * 3600
            seconds += (Double(parts[1]) ?? 0) * 60
            seconds += Double(parts[2]) ?? 0
        } else {
            // MM:SS.mmm
            seconds += (Double(parts[0]) ?? 0) * 60
            seconds += Double(parts[1]) ?? 0
        }

        return seconds
    }
}
