import Foundation

/// Fetches a download's side assets (poster, backdrop, subtitle files) to disk.
///
/// These used to go through `URLSession.shared`, which never sees the app's
/// `CertificateValidationDelegate`: on a self-signed or pinned server the video
/// downloaded (the background session has its own trust handling) while every
/// poster, backdrop and subtitle failed, with the error swallowed. The live
/// fetcher shares `JellyfinClient`'s session, so one trust policy covers the
/// API, artwork and downloads alike.
///
/// It also refuses a non-2xx answer: a proxy's HTML 404 for a missing backdrop
/// used to be saved as `backdrop.jpg`.
struct DownloadAssetFetcher: Sendable {
    enum FetchError: Error, Equatable {
        case badStatus(Int)
        case tooLarge
    }

    let session: URLSession

    #if DEBUG
    /// Tests only: stands in for the app's session, which is made at launch.
    nonisolated(unsafe) static var sessionForTesting: URLSession?
    #endif

    /// The app's trust-aware session (the same one the API client uses).
    static func live() async -> DownloadAssetFetcher {
        #if DEBUG
        if let sessionForTesting { return DownloadAssetFetcher(session: sessionForTesting) }
        #endif
        return DownloadAssetFetcher(session: await JellyfinClient.shared.urlSession)
    }

    /// Downloads `request` and moves the body to `destination`. Throws on a
    /// transport failure or a non-2xx status; nothing is written then.
    /// Moved on the main thread, where a download is cancelled and its folder
    /// deleted: a picture that arrives later used to bring the folder back.
    func fetch(_ request: URLRequest, to destination: URL) async throws {
        // The token stays with its own server.
        let (tempURL, response) = try await session.download(for: request, delegate: SashimiImagePipeline.sessionDelegate)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: tempURL)
            throw FetchError.badStatus(http.statusCode)
        }
        try await Self.place(tempURL, at: destination)
    }

    /// The same for a file that may be far larger than it is worth: refused
    /// on the length the server states, before any of it is read, or else as
    /// soon as more than `limit` bytes have come.
    func fetch(_ request: URLRequest, to destination: URL, limit: Int64) async throws {
        let (body, response) = try await session.bytes(for: request, delegate: SashimiImagePipeline.sessionDelegate)
        // Stops the rest of it. Nothing to stop once all of it has come.
        defer { body.task.cancel() }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FetchError.badStatus(http.statusCode)
        }
        // -1 when the server doesn't say.
        guard response.expectedContentLength <= limit else { throw FetchError.tooLarge }

        let partial = FileManager.default.temporaryDirectory.appendingPathComponent("asset-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: partial) }
        try Data().write(to: partial)
        let file = try FileHandle(forWritingTo: partial)
        defer { try? file.close() }
        let chunk = 65_536
        var buffer: [UInt8] = []
        buffer.reserveCapacity(chunk)
        var written: Int64 = 0
        func flush() throws {
            written += Int64(buffer.count)
            guard written <= limit else { throw FetchError.tooLarge }
            try file.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        }
        for try await byte in body {
            buffer.append(byte)
            if buffer.count == chunk { try flush() }
        }
        try flush()
        try await Self.place(partial, at: destination)
    }

    @MainActor
    static func place(_ file: URL, at destination: URL) throws {
        guard !Task.isCancelled else {
            try? FileManager.default.removeItem(at: file)
            throw CancellationError()
        }
        try DownloadFileManager.moveFile(from: file, to: destination)
    }

    /// A log-safe description: a URLError's description carries the request
    /// URL (the server address), so only its code is logged.
    static func logDescription(of error: Error) -> String {
        if let urlError = error as? URLError { return "URLError \(urlError.code.rawValue)" }
        if let fetchError = error as? FetchError, case .badStatus(let status) = fetchError { return "HTTP \(status)" }
        return String(describing: type(of: error))
    }
}
