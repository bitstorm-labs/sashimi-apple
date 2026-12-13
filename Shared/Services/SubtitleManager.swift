import SwiftUI
import AVFoundation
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

    private var cues: [SubtitleCue] = []
    // The observer token is stored together with a strong reference to the
    // player it was created on: removeTimeObserver must be called on that
    // exact player (calling it on a different player throws
    // NSInvalidArgumentException, and letting the player dealloc with a live
    // observer throws NSInternalInconsistencyException).
    private var timeObservation: (token: Any, player: AVPlayer)?

    /// Loads subtitles from a downloaded .vtt on disk.
    ///
    /// Offline playback has no server to fetch from, so the network path above
    /// can never work there -- downloaded subtitle files were being written and
    /// then never read by anything.
    /// - Returns: whether the file could be read.
    @discardableResult
    func loadSubtitles(fileURL: URL) async -> Bool {
        isLoading = true
        currentCue = nil
        cues = []
        defer { isLoading = false }

        do {
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            cues = parseWebVTT(contents)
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

    /// The Jellyfin subtitle request for one track, or nil when the server or
    /// its credential is unknown. A saved `serverID` uses that server's own
    /// scoped token (with the legacy fallback); no `serverID` uses the active
    /// server and the unscoped legacy token. The token travels in a header,
    /// never in the URL.
    static func subtitleRequest(
        itemId: String,
        subtitleIndex: Int,
        serverID: String?,
        sessionManager: SessionManager
    ) -> URLRequest? {
        let serverURL: URL?
        let accessToken: String?
        if let serverID,
           let server = sessionManager.servers.first(where: { $0.id == serverID }) {
            serverURL = server.url
            accessToken = sessionManager.token(for: server, allowLegacyFallback: true)
        } else {
            serverURL = sessionManager.serverURL
            accessToken = KeychainHelper.get(forKey: "accessToken")
        }
        guard let serverURL, let accessToken else { return nil }

        let url = serverURL
            .appendingPathComponent("Videos/\(itemId)/\(itemId)/Subtitles/\(subtitleIndex)/Stream.vtt")
        var request = URLRequest(url: url)
        request.setValue(accessToken, forHTTPHeaderField: "X-Emby-Token")
        return request
    }

    /// - Returns: whether the server returned subtitles for the track.
    @discardableResult
    func loadSubtitles(itemId: String, subtitleIndex: Int, serverID: String? = nil) async -> Bool {
        isLoading = true
        currentCue = nil
        cues = []

        guard let request = Self.subtitleRequest(
            itemId: itemId,
            subtitleIndex: subtitleIndex,
            serverID: serverID,
            sessionManager: SessionManager.shared
        ) else {
            isLoading = false
            return false
        }

        do {
            let session = await JellyfinClient.shared.urlSession
            let (data, response) = try await session.data(for: request)
            guard let vttContent = Self.vttText(from: data, response: response) else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                logger.error("Subtitle request for item \(itemId, privacy: .public) index \(subtitleIndex) returned HTTP \(status)")
                isLoading = false
                return false
            }
            cues = parseWebVTT(vttContent)
        } catch {
            // Subtitle loading failed — no subtitles will be shown
            logger.error("Failed to load subtitles for item \(itemId, privacy: .public) index \(subtitleIndex): \(error.localizedDescription, privacy: .public)")
            isLoading = false
            return false
        }

        isLoading = false
        return true
    }

    func clear() {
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

    func stopTracking() {
        if let observation = timeObservation {
            observation.player.removeTimeObserver(observation.token)
        }
        timeObservation = nil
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

    private func updateCurrentCue(at time: Double) {
        let activeCue = cues.first { cue in
            time >= cue.startTime && time < cue.endTime
        }

        if activeCue?.id != currentCue?.id {
            currentCue = activeCue
        }
    }

    private func parseWebVTT(_ content: String) -> [SubtitleCue] {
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

    private func parseTimestampLine(_ line: String) -> (Double, Double)? {
        // Format: "00:00:02.294 --> 00:00:04.046 region:subtitle line:90%"
        let parts = line.components(separatedBy: "-->")
        guard parts.count >= 2 else { return nil }

        let startStr = parts[0].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? ""
        let endStr = parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? ""

        guard let start = parseTimestamp(startStr),
              let end = parseTimestamp(endStr) else { return nil }

        return (start, end)
    }

    private func parseTimestamp(_ str: String) -> Double? {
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
