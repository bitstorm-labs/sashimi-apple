import Foundation

/// Why a Quick Connect request can't go on.
enum QuickConnectError: Error, Equatable {
    /// The server no longer knows the request: it expires them after 10
    /// minutes and then answers 404.
    case expired
    /// The server has Quick Connect turned off (it answers 401).
    case disabled
}

/// The server calls a Quick Connect sign-in makes, behind a seam so the
/// polling state machine can be tested without a server.
/// What a server said about Quick Connect (#999). A server that couldn't
/// be asked (a rejected certificate, an unknown host) used to read as
/// "turned off" and the button just vanished; `unreachable` carries why.
enum QuickConnectAvailability: Equatable, Sendable {
    case enabled
    case disabled
    case unreachable(message: String)
}

protocol QuickConnectService: Sendable {
    func isEnabled(serverURL: URL) async -> Bool
    func availability(serverURL: URL) async -> QuickConnectAvailability
    func initiate(serverURL: URL) async throws -> QuickConnectResult
    /// Throws `QuickConnectError.expired` once the server has dropped the request.
    func state(serverURL: URL, secret: String) async throws -> QuickConnectResult
    /// Exchanges an approved request for a session and saves it exactly as a
    /// password sign-in would.
    func signIn(serverURL: URL, secret: String) async throws
}

extension QuickConnectService {
    /// Services that only know yes or no (test stubs).
    func availability(serverURL: URL) async -> QuickConnectAvailability {
        await isEnabled(serverURL: serverURL) ? .enabled : .disabled
    }
}

/// Talks to the real server. The code request and polling run on a client of
/// their own, never `JellyfinClient.shared`: the login screen is also the Add
/// Server sheet, and pointing the shared client at a candidate server while
/// a session is live would break that session. Only the final sign-in goes
/// through `SessionManager`, the same way a password sign-in does.
actor LiveQuickConnectService: QuickConnectService {
    static let shared = LiveQuickConnectService()

    /// The client for the address in use, reused across polls: a fresh
    /// client per poll would build a URLSession every three seconds. Only the
    /// latest address keeps one. The availability check runs for each address
    /// typed into the login form, and keeping a client per address left
    /// their sessions behind (#999); the one replaced is closed.
    private var current: (url: URL, client: JellyfinClient)?

    private func client(for serverURL: URL) async -> JellyfinClient {
        if let current, current.url == serverURL { return current.client }
        let client = JellyfinClient()
        await client.configure(serverURL: serverURL, deviceId: JellyfinClient.installDeviceId())
        let replaced = current?.client
        current = (serverURL, client)
        await replaced?.close()
        return client
    }

    func isEnabled(serverURL: URL) async -> Bool {
        await availability(serverURL: serverURL) == .enabled
    }

    func availability(serverURL: URL) async -> QuickConnectAvailability {
        await client(for: serverURL).quickConnectAvailability()
    }

    func initiate(serverURL: URL) async throws -> QuickConnectResult {
        do {
            let request = try await client(for: serverURL).initiateQuickConnect()
            await SessionManager.shared.quickConnectCodeIssued(serverURL: serverURL, secret: request.secret)
            return request
        } catch {
            throw Self.translate(error)
        }
    }

    func state(serverURL: URL, secret: String) async throws -> QuickConnectResult {
        do {
            return try await client(for: serverURL).quickConnectState(secret: secret)
        } catch {
            throw Self.translate(error)
        }
    }

    func signIn(serverURL: URL, secret: String) async throws {
        try await SessionManager.shared.loginWithQuickConnect(serverURL: serverURL, secret: secret)
    }

    /// 404 = the server has forgotten the request; 401 (surfaced by the
    /// client as `invalidCredentials`) = Quick Connect is switched off, and so
    /// is a 403: no account is involved yet that could be refused.
    static func translate(_ error: Error) -> Error {
        switch error {
        case JellyfinError.httpError(statusCode: 404):
            return QuickConnectError.expired
        case JellyfinError.invalidCredentials, JellyfinError.signInNotAllowed:
            return QuickConnectError.disabled
        default:
            return error
        }
    }
}
