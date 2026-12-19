import Foundation
import os

private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "ThemeSongPlayer")

/// Fetches a theme in one request to its own temporary file, for
/// `ThemeSongPlayer.localCopy`. The player deletes the file when the theme is
/// torn down, so concurrent visits never share or delete each other's file.
///
/// A theme must still start promptly on a slow or remote server, as it did
/// when AVPlayer streamed it: a download not finished within `deadline`, or
/// larger than `maxBytes`, is dropped and the server URL is streamed instead
/// (AVPlayer's range requests, the old behaviour). Any transport failure does
/// the same; an HTTP error is silence.
enum ThemeSongDownload {
    static let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ThemeSongs", isDirectory: true)
    static let deadline: Duration = .milliseconds(3500)

    /// Theme URLs carry the server token in the query (Plex's `X-Plex-Token`,
    /// Jellyfin's `api_key`), so the download never touches a disk cache or
    /// cookie store: `URLSession.shared` would write the URL, token and all,
    /// to `URLCache.shared`. AVPlayer, which fetched themes before, never did.
    static let session = makeSession()

    static func makeSession(protocolClasses: [AnyClass] = []) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.protocolClasses = protocolClasses + (configuration.protocolClasses ?? [])
        // The server's certificate policy: on a self-signed server the
        // download used to fail and the theme quietly streamed instead.
        return TrustedSessions.make(configuration: configuration)
    }
    static let maxBytes: Int64 = 20 * 1024 * 1024

    private enum Outcome: Sendable {
        case file(URL)
        case httpError
        case stream
    }

    /// The file to play, the server URL to stream, or nil (an HTTP error, or
    /// the visit ended: the task was cancelled).
    static func playableURL(
        for url: URL, session: URLSession = session,
        deadline: Duration = deadline, maxBytes: Int64 = maxBytes
    ) async -> URL? {
        let outcome = await withTaskGroup(of: Outcome.self) { group in
            group.addTask { await download(url, session: session, maxBytes: maxBytes) }
            group.addTask {
                try? await Task.sleep(for: deadline)
                return .stream
            }
            let first = await group.next() ?? .stream
            group.cancelAll()
            // The deadline can win while the download has just finished: a
            // file nobody will play is deleted, not left in tmp.
            for await late in group {
                if case .file(let file) = late { discard(file) }
            }
            return first
        }
        guard !Task.isCancelled else {
            if case .file(let file) = outcome { discard(file) }
            return nil
        }
        switch outcome {
        case .file(let file): return file
        case .httpError: return nil
        case .stream:
            logger.debug("theme download not done in time or too large; streaming it")
            return url
        }
    }

    /// Deletes a downloaded theme; a server URL is left alone.
    static func discard(_ url: URL) {
        guard url.isFileURL, url.path.hasPrefix(directory.path) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func download(_ url: URL, session: URLSession, maxBytes: Int64) async -> Outcome {
        let limit = SizeLimit(maxBytes: maxBytes)
        do {
            let (temporary, response) = try await session.download(from: url, delegate: limit)
            // The download's own file is the caller's to delete: gone after a
            // move, removed here on every other way out (an HTTP error, over
            // the cap, a failed move).
            defer { try? FileManager.default.removeItem(at: temporary) }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return .httpError }
            if response.expectedContentLength > maxBytes { return .stream }
            let fileManager = FileManager.default
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(fileExtension(response, url))
            try fileManager.moveItem(at: temporary, to: file)
            // Backs up the delegate's early cancel when no length was sent.
            let size = (try? fileManager.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0
            if Task.isCancelled || size > maxBytes {
                discard(file)
                return .stream
            }
            return .file(file)
        } catch {
            if !limit.exceeded { logger.debug("theme download failed: \(error.localizedDescription)") }
            return .stream
        }
    }

    /// Cancels the download as soon as it is known to be larger than the cap.
    private final class SizeLimit: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let maxBytes: Int64
        private let lock = NSLock()
        private var tooLarge = false
        var exceeded: Bool { lock.withLock { tooLarge } }

        init(maxBytes: Int64) { self.maxBytes = maxBytes }

        func urlSession(
            _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
        ) {
            guard totalBytesWritten > maxBytes || totalBytesExpectedToWrite > maxBytes else { return }
            lock.withLock { tooLarge = true }
            downloadTask.cancel()
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    }

    /// AVPlayer picks the decoder by extension for a local file. Plex theme
    /// paths have none, so the response's type decides.
    static func fileExtension(_ response: URLResponse, _ url: URL) -> String {
        switch response.mimeType?.lowercased() {
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/mp4", "audio/x-m4a", "audio/aac": return "m4a"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/wav", "audio/x-wav": return "wav"
        default: return url.pathExtension.isEmpty ? "mp3" : url.pathExtension
        }
    }
}
