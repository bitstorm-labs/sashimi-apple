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
    /// The code is no longer on screen, whatever became of it.
    func forget(secret: String) async
}

extension QuickConnectService {
    /// Services that keep nothing per code (test stubs).
    func forget(secret: String) async {}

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

    /// The client for the address and id in use, reused across polls: a fresh
    /// client per poll would build a URLSession every three seconds. Only the
    /// latest keeps one. The availability check runs for each address
    /// typed into the login form, and keeping a client per address left
    /// their sessions behind (#999); the one replaced is closed.
    private var current: Connection?

    private struct Connection {
        let url: URL
        let deviceId: String
        let client: JellyfinClient
    }

    /// The id each code was asked for with: the polls and the exchange use the
    /// same one (#1109).
    private(set) var deviceIds: [String: String] = [:]

    /// The latest code, until it is approved. If it was shown for a while and
    /// nobody could approve it, the next one for that server has the install's
    /// id, for accounts limited to certain devices. Looking at the page for a
    /// moment doesn't do that: the install's id is shared.
    private var latest: Shown?

    private struct Shown {
        let url: URL
        let secret: String
        let since: ContinuousClock.Instant
        /// When it left the screen.
        var until: ContinuousClock.Instant?
        var hasExpired = false
    }

    static let triedLongEnough: Duration = .seconds(30)
    private let now: @Sendable () -> ContinuousClock.Instant

    init(now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.now = now
    }

    private func couldNotBeApproved(at serverURL: URL) -> Bool {
        guard let latest, latest.url == serverURL else { return false }
        return latest.hasExpired || (latest.until ?? now()) - latest.since >= Self.triedLongEnough
    }

    private func client(for serverURL: URL, deviceId: String) async -> JellyfinClient {
        if let current, current.url == serverURL, current.deviceId == deviceId { return current.client }
        let client = JellyfinClient()
        await client.configure(serverURL: serverURL, deviceId: deviceId)
        let replaced = current?.client
        current = Connection(url: serverURL, deviceId: deviceId, client: client)
        await replaced?.close()
        return client
    }

    func isEnabled(serverURL: URL) async -> Bool {
        await availability(serverURL: serverURL) == .enabled
    }

    func availability(serverURL: URL) async -> QuickConnectAvailability {
        await client(for: serverURL, deviceId: JellyfinClient.installDeviceId()).quickConnectAvailability()
    }

    func initiate(serverURL: URL) async throws -> QuickConnectResult {
        do {
            let deviceId = couldNotBeApproved(at: serverURL) ? JellyfinClient.installDeviceId() : ServerDeviceID.fresh()
            let request = try await client(for: serverURL, deviceId: deviceId).initiateQuickConnect()
            deviceIds[request.secret] = deviceId
            latest = Shown(url: serverURL, secret: request.secret, since: now())
            return request
        } catch {
            throw Self.translate(error)
        }
    }

    func state(serverURL: URL, secret: String) async throws -> QuickConnectResult {
        do {
            let request = try await client(for: serverURL, deviceId: deviceId(of: secret)).quickConnectState(secret: secret)
            if request.authenticated, latest?.secret == secret { latest = nil }
            return request
        } catch {
            let error = Self.translate(error)
            if error as? QuickConnectError == .expired, latest?.secret == secret { latest?.hasExpired = true }
            throw error
        }
    }

    func signIn(serverURL: URL, secret: String) async throws {
        let deviceId = try deviceId(of: secret)
        try await SessionManager.shared.loginWithQuickConnect(serverURL: serverURL, secret: secret, deviceId: deviceId)
    }

    /// Signed in, with a code or without one.
    func signedIn() {
        latest = nil
    }

    func forget(secret: String) {
        deviceIds[secret] = nil
        if latest?.secret == secret { latest?.until = now() }
    }

    /// A code this service didn't ask for is one it knows nothing about.
    private func deviceId(of secret: String) throws -> String {
        guard let deviceId = deviceIds[secret] else { throw QuickConnectError.expired }
        return deviceId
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
