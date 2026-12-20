import Foundation
import os

/// Failures of Plex requests, mapped from HTTP and transport outcomes.
enum PlexError: LocalizedError, Equatable {
    case notSignedIn
    case unauthorized
    case network
    case decoding
    case httpStatus(Int)
    /// Plex's own text for a refused remote playback, shown verbatim.
    case remotePlaybackRefused(message: String)
    /// A gated feature reached anyway.
    case unsupported

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return String(localized: "Sign in with Plex first.")
        case .unauthorized: return String(localized: "Plex no longer accepts this sign-in. Sign in again.")
        case .network: return String(localized: "Couldn't reach Plex.")
        case .decoding: return String(localized: "Plex sent a response Sashimi couldn't read.")
        case .httpStatus(let status): return String(localized: "Plex answered with status \(status).")
        case .remotePlaybackRefused(let message): return message
        case .unsupported: return String(localized: "Plex doesn't support this.")
        }
    }
}

/// Shared request plumbing for plex.tv and Plex Media Server calls.
enum PlexHTTP {
    /// Tests only: URLProtocol classes put in front of the session `session`
    /// returns from then on.
    nonisolated(unsafe) static var testURLProtocolClasses: [AnyClass] = []

    /// One session per set of test protocol classes; the app only ever has
    /// the empty set, so it builds exactly one.
    private static let sessions = OSAllocatedUnfairLock<[[ObjectIdentifier]: URLSession]>(initialState: [:])

    /// The one ephemeral session every Plex request goes through (plex.tv,
    /// servers, `/identity` probes). Shared rather than made per client, so
    /// short-lived clients (a refresh, a subtitle load, a report flush) leave
    /// no session behind. Tests' `testURLProtocolClasses` still apply: a new
    /// set of classes gets its own session.
    static var session: URLSession {
        let classes = testURLProtocolClasses
        let key = classes.map { ObjectIdentifier($0) }
        return sessions.withLock { cache in
            if let session = cache[key] { return session }
            let session = makeSession(protocolClasses: classes)
            cache[key] = session
            return session
        }
    }

    private static func makeSession(protocolClasses: [AnyClass]) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.waitsForConnectivity = false
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.protocolClasses = protocolClasses + (config.protocolClasses ?? [])
        // A server's own certificate the person allowed works here too.
        return TrustedSessions.make(configuration: config)
    }

    /// The headers every Plex request carries. The token travels in a header,
    /// never in the URL. `X-Plex-Client-Identifier` is the install's one
    /// plex.tv device identity, so plex.tv lists a single "Sashimi" device.
    static func headers(token: String?, defaults: UserDefaults) -> [String: String] {
        headers(token: token, clientIdentifier: PlexClientIdentity.identifier(defaults: defaults))
    }

    /// The same headers for an identifier already read from
    /// `PlexClientIdentity` (`PlexPinClient` holds it rather than defaults).
    static func headers(token: String?, clientIdentifier: String) -> [String: String] {
        var headers: [String: String] = [
            "Accept": "application/json",
            "X-Plex-Product": PlexPinClient.product,
            "X-Plex-Client-Identifier": clientIdentifier,
            "X-Plex-Version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        ]
        #if os(tvOS)
        headers["X-Plex-Platform"] = "tvOS"
        headers["X-Plex-Device-Name"] = "Sashimi (Apple TV)"
        #else
        headers["X-Plex-Platform"] = "iOS"
        headers["X-Plex-Device-Name"] = "Sashimi (iPhone/iPad)"
        #endif
        if let token, !token.isEmpty { headers["X-Plex-Token"] = token }
        return headers
    }

    /// Sends `request` and returns the body and response of any HTTP answer
    /// except a 401 (`.unauthorized`). Transport failures are `.network`, a
    /// non-HTTP response `.decoding`; cancellation stays a `CancellationError`.
    /// For callers that read a non-2xx body (the transcoder's refusals).
    static func response(for request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw PlexError.network
        }
        guard let http = response as? HTTPURLResponse else { throw PlexError.decoding }
        if http.statusCode == 401 { throw PlexError.unauthorized }
        return (data, http)
    }

    /// Sends `request` and returns the body of a 2xx answer; maps every other
    /// outcome to a `PlexError`. Cancellation stays a `CancellationError`.
    static func data(for request: URLRequest, session: URLSession) async throws -> Data {
        let (data, http) = try await response(for: request, session: session)
        guard (200..<300).contains(http.statusCode) else { throw PlexError.httpStatus(http.statusCode) }
        return data
    }
}
