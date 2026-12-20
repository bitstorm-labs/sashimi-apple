import Foundation

/// Why a request never got an answer from the server, for the message a
/// viewer sees (`JellyfinError.networkError`). Every transport failure used
/// to read "No internet connection. Check your network.", so a viewer on a
/// self-signed server whose certificate was refused was told their internet
/// was down (#999).
///
/// Pure: classifies an error value only, so every case is unit tested
/// without a network. Sign-in has its own copy (`SignInFailure`), written for
/// someone still typing the address.
enum TransportFailure: Equatable, Sendable {
    case certificateRejected
    case hostNotFound
    /// App Transport Security blocked a plain-http address.
    case insecureAddressBlocked
    case timedOut
    case offline
    /// Anything else: the server didn't answer.
    case unreachable

    var message: String {
        switch self {
        case .certificateRejected:
            return String(localized: "The server's security certificate was rejected. Check the server's HTTPS certificate.")
        case .hostNotFound:
            return String(localized: "Can't find the server. Check the server address.")
        case .insecureAddressBlocked:
            return String(localized: "This server needs a secure (https://) address.")
        case .timedOut:
            return String(localized: "The server took too long to answer. Try again.")
        case .offline:
            return String(localized: "No internet connection. Check your network.")
        case .unreachable:
            return String(localized: "Couldn't reach the server. Check that it's running and try again.")
        }
    }

    static func classify(_ error: Error) -> TransportFailure {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return .unreachable }
        switch URLError.Code(rawValue: nsError.code) {
        case .secureConnectionFailed,
             .serverCertificateHasBadDate,
             .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid,
             .clientCertificateRejected,
             .clientCertificateRequired:
            return .certificateRejected
        case .cannotFindHost, .dnsLookupFailed:
            return .hostNotFound
        case .appTransportSecurityRequiresSecureConnection:
            return .insecureAddressBlocked
        case .timedOut:
            return .timedOut
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
            return .offline
        default:
            return .unreachable
        }
    }
}
