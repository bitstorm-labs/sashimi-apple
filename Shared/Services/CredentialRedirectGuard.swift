import Foundation

/// Whether a request's credential may follow a redirect.
///
/// URLSession copies a request's headers onto every redirect, wherever it
/// points, so a token header would reach any host a server, proxy or CDN
/// redirects to. The credential belongs to the server the request was built
/// for: it may follow a redirect only to that same server.
enum CredentialRedirectPolicy {
    /// Headers that carry a Jellyfin or Plex credential.
    static let credentialHeaders = [
        "Authorization", "X-Emby-Authorization", "X-Emby-Token", "X-MediaBrowser-Token", "X-Plex-Token"
    ]

    /// Same host, and either the same scheme and port or an upgrade from
    /// http to https (a server that redirects its plain address to its TLS
    /// one, such as Jellyfin's "require https"). Anything else is another
    /// server, or a downgrade to cleartext.
    static func keepsCredential(from original: URL?, to target: URL?) -> Bool {
        guard let original, let target,
              let originalHost = original.host?.lowercased(), !originalHost.isEmpty,
              originalHost == target.host?.lowercased() else { return false }
        let from = original.scheme?.lowercased()
        let to = target.scheme?.lowercased()
        if from == "http", to == "https" { return true }
        return from == to && effectivePort(original) == effectivePort(target)
    }

    /// `request` (the redirect URLSession is about to follow) without its
    /// credential headers unless `keepsCredential` allows them. A picture's
    /// go on only to another picture of the same server.
    static func redirected(_ request: URLRequest, from original: URL?) -> URLRequest {
        let picture = original.flatMap(PictureAddress.init)
        let staysAPicture = picture == nil || picture == request.url.flatMap(PictureAddress.init)
        return staysAPicture && keepsCredential(from: original, to: request.url) ? request : withoutCredentials(request)
    }

    static func withoutCredentials(_ request: URLRequest) -> URLRequest {
        var stripped = request
        for header in credentialHeaders {
            stripped.setValue(nil, forHTTPHeaderField: header)
        }
        return stripped
    }

    private static func effectivePort(_ url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }
}

/// A session delegate that applies the app's certificate trust policy and
/// drops credential headers from redirects to another server
/// (`CredentialRedirectPolicy`). Used where requests carry a token header and
/// their URLs can come from the server: artwork (`SashimiImagePipeline`) and
/// subtitle files fetched for mpv (`EngineSubtitleFiles`).
final class CredentialRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let trust: CertificateValidationDelegate

    init(trust: CertificateValidationDelegate) {
        self.trust = trust
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // A picture on the web leads to another one, or there is none: the
        // redirect itself is then the answer, which isn't a picture.
        if let original = task.originalRequest, WebPicture.isMarked(original), request.url.map(WebPicture.isOne) != true {
            completionHandler(nil)
            return
        }
        // Measured against the first request: that is the server the
        // credential was attached for.
        completionHandler(CredentialRedirectPolicy.redirected(request, from: task.originalRequest?.url))
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        trust.urlSession(session, didReceive: challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        trust.urlSession(session, task: task, didReceive: challenge, completionHandler: completionHandler)
    }
}

/// The one way to make a URLSession outside `JellyfinClient`: the app's
/// certificate trust policy (so a self-signed host the person allowed works
/// there too) and `CredentialRedirectGuard`'s redirect rule. Seerr, Plex and
/// theme-song sessions used to be bare, so a self-signed Requests server
/// failed with no explanation and a theme quietly fell back to streaming
/// (#999). Make each session once and keep it: a session holds its delegate
/// until it is invalidated.
enum TrustedSessions {
    static func make(configuration: URLSessionConfiguration) -> URLSession {
        URLSession(
            configuration: configuration,
            delegate: CredentialRedirectGuard(trust: JellyfinClient.shared.certificateDelegate),
            delegateQueue: nil
        )
    }
}
