import Foundation
import os

/// Sideloaded subtitles for mpv, fetched by the app and handed to the engine
/// as local files.
///
/// mpv can only authenticate a download through its global
/// `http-header-fields`, which then rides on every later request of the load,
/// redirects to other hosts included. Fetching the file here keeps the
/// credential on a session that drops it from cross-server redirects
/// (`CredentialRedirectGuard`), and mpv never holds a token.
enum EngineSubtitleFiles {
    private static let logger = Logger(subsystem: "com.mondominator.sashimi", category: "EngineSubtitles")

    /// Subtitle files are small; anything larger is not one.
    static let maxBytes = 20 * 1024 * 1024

    static let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("engine-subtitles", isDirectory: true)

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        configuration.urlCache = nil
        configuration.protocolClasses = JellyfinClient.testURLProtocolClasses + (configuration.protocolClasses ?? [])
        return URLSession(
            configuration: configuration,
            delegate: CredentialRedirectGuard(trust: JellyfinClient.shared.certificateDelegate),
            delegateQueue: nil
        )
    }()

    /// Downloads `request` to a new file under `directory`. Nil on any
    /// failure (the caller says the subtitle couldn't load).
    static func fetch(_ request: URLRequest) async -> URL? {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  !data.isEmpty, data.count <= maxBytes else { return nil }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent(fileName(for: request.url))
            try data.write(to: file, options: .atomic)
            return file
        } catch {
            logger.error("Subtitle download failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// A fresh name, keeping a short alphanumeric extension from the URL
    /// (mpv uses it as a format hint) and nothing else from the server.
    static func fileName(for url: URL?) -> String {
        let ext = url?.pathExtension.lowercased() ?? ""
        let safe = !ext.isEmpty && ext.count <= 4 && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return UUID().uuidString + (safe ? ".\(ext)" : "")
    }

    /// Deletes every fetched file (a new load, or the player closing).
    static func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}
