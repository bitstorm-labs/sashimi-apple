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
