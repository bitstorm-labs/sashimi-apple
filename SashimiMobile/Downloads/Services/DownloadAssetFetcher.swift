import Foundation
import os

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

    /// `request`, or one for the address its server sends it on to: iOS is
    /// given the address the video comes from. Asked for with HEAD, for which
    /// Jellyfin doesn't start to convert anything.
    func settled(_ request: URLRequest) async throws -> URLRequest {
        var question = request
        question.httpMethod = "HEAD"
        let forwarding = Forwarding()
        _ = try await session.data(for: question, delegate: forwarding)
        return forwarding.target.map { URLRequest(url: $0) } ?? request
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

/// Notes the first address that isn't the server's own, and goes no further.
private final class Forwarding: NSObject, URLSessionTaskDelegate {
    private let noted = OSAllocatedUnfairLock<URL?>(initialState: nil)
    var target: URL? { noted.withLock { $0 } }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard !CredentialRedirectPolicy.keepsCredential(from: task.originalRequest?.url, to: request.url) else {
            return completionHandler(request)
        }
        noted.withLock { $0 = request.url }
        completionHandler(nil)
    }
}
