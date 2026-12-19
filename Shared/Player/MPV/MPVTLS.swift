import CryptoKit
import Foundation
import Security

/// TLS for mpv's own connections. mpv defaults to `tls-verify=no`, so its
/// https requests (which carry `api_key` or the Authorization header) would
/// accept any certificate. MPVKit's FFmpeg uses GnuTLS, which on tvOS and
/// iOS has no access to the system trust store, so verification needs a CA
/// file: the trust anchor of the chain the system itself accepted for that
/// host (recorded by the app's TLS check, or by a one-off probe). A host the
/// system doesn't trust (self-signed, expired, a pinned exception) gets no CA
/// file, mpv's load fails, and the play falls back to AVPlayer
/// (`EngineFallbackPolicy`), which uses the app's own pinned check.
enum MPVTLS {
    /// The mpv properties for one load. `tls-verify` is always on; an empty
    /// `tls-ca-file` makes every https certificate fail, never pass.
    static func properties(caFile: String?) -> [(String, String)] {
        [("tls-verify", "yes"), ("tls-ca-file", caFile ?? "")]
    }

    /// PEM text for one DER certificate.
    static func pem(der: Data) -> String {
        let body = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN CERTIFICATE-----\n\(body)\n-----END CERTIFICATE-----\n"
    }

    /// The CA file for `url`'s host, written to the caches folder; nil for
    /// http (no TLS) and for a host the system doesn't trust.
    static func caFile(for url: URL) async -> String? {
        guard url.scheme?.lowercased() == "https", let host = url.host else { return nil }
        let anchor: Data?
        if let known = TLSAnchorStore.anchor(for: host) {
            anchor = known
        } else {
            anchor = await TLSAnchorProbe.anchor(for: url)
        }
        guard let anchor else { return nil }
        let name = SHA256.hash(data: anchor).prefix(8).map { String(format: "%02x", $0) }.joined()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("mpv-ca-\(name).pem")
        if !FileManager.default.fileExists(atPath: file.path) {
            guard (try? Data(pem(der: anchor).utf8).write(to: file, options: .atomic)) != nil else { return nil }
        }
        return file.path
    }
}

/// The root certificate of the last chain the system trusted, per host.
enum TLSAnchorStore {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var anchors: [String: Data] = [:]

    static func anchor(for host: String) -> Data? {
        lock.withLock { anchors[host.lowercased()] }
    }

    /// Call only after `SecTrustEvaluateWithError` succeeded for `trust`:
    /// the chain then ends at a system trust anchor.
    static func recordSystemTrusted(_ trust: SecTrust, host: String) {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let root = chain.last else { return }
        let der = SecCertificateCopyData(root) as Data
        lock.withLock { anchors[host.lowercased()] = der }
    }

    static func forget(host: String) {
        lock.withLock { anchors[host.lowercased()] = nil }
    }
}

/// One TLS handshake with the host under the system's own trust check, to
/// learn its anchor when the app hasn't talked to it yet (a Plex server's
/// address). Nothing is sent but a HEAD of the root.
enum TLSAnchorProbe {
    private final class Capture: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = challenge.protectionSpace.serverTrust else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            guard SecTrustEvaluateWithError(trust, nil) else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            TLSAnchorStore.recordSystemTrusted(trust, host: challenge.protectionSpace.host)
            completionHandler(.useCredential, URLCredential(trust: trust))
        }
    }

    static func anchor(for url: URL, timeout: TimeInterval = 5) async -> Data? {
        guard let host = url.host, var origin = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        origin.path = "/"
        origin.query = nil
        origin.fragment = nil
        origin.user = nil
        origin.password = nil
        guard let probeURL = origin.url else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        let session = URLSession(configuration: configuration, delegate: Capture(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: probeURL, timeoutInterval: timeout)
        request.httpMethod = "HEAD"
        _ = try? await session.data(for: request)
        return TLSAnchorStore.anchor(for: host)
    }
}
