import Foundation
import os

/// Where the Seerr session cookie is kept. Production uses the Keychain;
/// tests keep it in memory.
protocol SeerrCredentialStore: AnyObject {
    func cookie(forKey key: String) -> String?
    /// Whether the cookie (or its removal) was stored.
    @discardableResult
    func setCookie(_ cookie: String?, forKey key: String) -> Bool
}

final class KeychainSeerrCredentials: SeerrCredentialStore {
    func cookie(forKey key: String) -> String? {
        KeychainHelper.get(forKey: key)
    }

    @discardableResult
    func setCookie(_ cookie: String?, forKey key: String) -> Bool {
        if let cookie {
            return KeychainHelper.save(cookie, forKey: key)
        }
        return KeychainHelper.delete(forKey: key)
    }
}

enum SeerrAuthState: Equatable {
    /// No account: nothing about requests appears anywhere in the app.
    case notConfigured
    /// A sign-in is being exchanged for a session.
    case signingIn
    /// The TV is showing a plex.tv/link code (or the phone has Plex's sign-in
    /// page open) and waiting for the person.
    case awaitingPlex(code: String)
    case signedIn(SeerrUser)
    /// The server stopped accepting the session: Settings asks to sign in
    /// again; the rest of the app hides requests as if not set up.
    case expired

    var user: SeerrUser? {
        if case .signedIn(let user) = self { return user }
        return nil
    }

    /// A failed attempt leaves the old client and cookie in place, so a user
    /// who was signed in stays signed in (and one who had expired stays expired).
    var afterFailedSignIn: SeerrAuthState {
        switch self {
        case .signedIn, .expired: return self
        default: return .notConfigured
        }
    }
}

/// The person's Seerr account: which server, whether they're signed in, and
/// the client the request screens use. Each person signs in as themselves
/// (Plex or a Seerr username), so approvals and quotas work exactly as on
/// the website. No admin API key is ever stored.
@MainActor
final class SeerrSession: ObservableObject {  // swiftlint:disable:this type_body_length
    static let shared = SeerrSession(
        defaults: .standard,
        credentials: KeychainSeerrCredentials(),
        pollInterval: .seconds(2)
    )

    @Published private(set) var state: SeerrAuthState = .notConfigured
    /// The request server in use: the one the Jellyfin server sets (Sashimi
    /// Lists' Requests address), else the one the person entered. Nil until
    /// one exists: there is no default server, and with none the app makes no
    /// Seerr calls and shows no request UI.
    @Published private(set) var serverURL: URL?
    /// The Jellyfin server sets the address: Settings shows it locked and the
    /// address stored on this device is ignored (but kept, for when the
    /// server stops setting one).
    @Published private(set) var isServerAddressManaged = false
    /// The server's own name ("HomeVision"), for "from HomeVision".
    @Published private(set) var applicationTitle = "Seerr"
    @Published private(set) var partialRequestsEnabled = true
    @Published private(set) var localLoginEnabled = true
    @Published var errorMessage: String?
    /// Handed the Plex token once a Plex sign-in has succeeded, so the
    /// Watchlist can link the same account. It runs in the background and
    /// never delays or fails sign-in; its outcome never changes this
    /// session's state or messages. The token is not kept.
    var plexTokenObserver: (@MainActor (_ token: String) async -> Void)?
    #if DEBUG
    /// The most recent hand-off to `plexTokenObserver`, so tests can wait for
    /// it. Debug builds only; nothing waits on it.
    private(set) var lastPlexTokenHandOff: Task<Void, Never>?
    #endif
    /// Bumped after a request is sent or cancelled, so open lists reload.
    @Published private(set) var requestsRevision = 0
    /// The session came from a Plex sign-in, so "Sign out of Plex" also signs
    /// out of Requests. Persisted; cleared with the session.
    @Published private(set) var signedInWithPlex: Bool

    private(set) var client: SeerrClient?
    private let defaults: UserDefaults
    private let credentials: SeerrCredentialStore
    private let pollInterval: Duration
    private let plexPinLifetime: Duration
    /// The one shared Plex account: a Plex sign-in uses its token with no
    /// code, and a code sign-in fills it. Nil (iOS in v1): neither happens.
    private let plexAccount: PlexAccountProviding?
    /// How many PIN checks have started, so Plex's web page can give the poll
    /// one more after it closes.
    private(set) var plexPinChecks = 0
    private var plexWait: Task<Void, Never>?
    private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "SeerrSession")

    private enum Keys {
        static let server = "seerr.serverURL"
        /// The address the Jellyfin server last set, so a launch without the
        /// server (offline) still uses it.
        static let managedServer = "seerr.managedServerURL"
        static let userId = "seerr.user.id"
        static let userName = "seerr.user.name"
        static let permissions = "seerr.user.permissions"
        static let title = "seerr.applicationTitle"
        static let signedInWithPlex = "seerr.signedInWithPlex"
        /// Server-set addresses the person agreed to sign in to (lowercased).
        static let confirmedAddresses = "seerr.confirmedServerAddresses"
    }

    init(defaults: UserDefaults, credentials: SeerrCredentialStore, pollInterval: Duration,
         plexPinLifetime: Duration = .seconds(15 * 60),
         plexAccount: PlexAccountProviding? = PlexAccountStore.sharedSignIn) {
        self.defaults = defaults
        self.credentials = credentials
        self.pollInterval = pollInterval
        self.plexPinLifetime = plexPinLifetime
        self.plexAccount = plexAccount
        signedInWithPlex = defaults.bool(forKey: Keys.signedInWithPlex)
        let managed = defaults.string(forKey: Keys.managedServer)
            .flatMap(Self.normalizedServerURL)
            .flatMap { Self.acceptsServerSetAddress($0) ? $0 : nil }
        serverURL = managed ?? defaults.string(forKey: Keys.server).flatMap(Self.normalizedServerURL)
        isServerAddressManaged = managed != nil
        applicationTitle = defaults.string(forKey: Keys.title) ?? "Seerr"
    }

    var isActive: Bool { state.user != nil }

    /// Signing in needs a request server to sign in to.
    var canSignIn: Bool { serverURL != nil }

    /// Settings enables the sign-in buttons only for an address that would
    /// be accepted.
    static func canSignIn(serverText: String) -> Bool {
        normalizedServerURL(serverText) != nil
    }

    /// What the signed-in account may do; none while signed out.
    var permissions: SeerrPermissions { state.user?.permissionSet ?? [] }

    /// "requests.example.com" → https://requests.example.com; trailing slashes dropped. Only
    /// http and https.
    nonisolated static func normalizedServerURL(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") { trimmed = "https://" + trimmed }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// The Keychain account for one server's cookie, so a second household's
    /// server never receives this one's session.
    static func cookieKey(for url: URL) -> String {
        "seerr.session.\(url.absoluteString.lowercased())"
    }

    /// Only while signed out, and not while the server sets the address: a
    /// session belongs to the server that issued it.
    @discardableResult
    func setServerAddress(_ text: String) -> Bool {
        guard !isActive, !isServerAddressManaged, let url = Self.normalizedServerURL(text) else { return false }
        if url != serverURL {
            serverURL = url
            defaults.set(url.absoluteString, forKey: Keys.server)
            if state == .expired { state = .notConfigured }
        }
        return true
    }

    /// The Jellyfin server's Requests address (nil: it sets none, or its
    /// plugin is too old). When the address in use changes, this device's
    /// session for the old one is set aside (its cookie stays, keyed by that
    /// server) and a saved session for the new one is restored.
    func setServerManagedAddress(_ suggested: URL?) async {
        let url = suggested.flatMap { Self.acceptsServerSetAddress($0) ? $0 : nil }
        if suggested != nil, url == nil {
            logger.warning("Ignored a server-set Requests address: plain http off the local network")
        }
        if let url {
            defaults.set(url.absoluteString, forKey: Keys.managedServer)
        } else {
            defaults.removeObject(forKey: Keys.managedServer)
        }
        isServerAddressManaged = url != nil
        let effective = url ?? defaults.string(forKey: Keys.server).flatMap(Self.normalizedServerURL)
        guard effective != serverURL else { return }
        plexWait?.cancel()
        client = nil
        defaults.removeObject(forKey: Keys.userId)
        defaults.removeObject(forKey: Keys.userName)
        defaults.removeObject(forKey: Keys.permissions)
        // The flag described the old server's session.
        setSignedInWithPlex(false)
        state = .notConfigured
        serverURL = effective
        await restore()
    }

    /// No Jellyfin server is left to set the Requests address: the address
    /// in use becomes this device's own, so it stays signed in and the person
    /// can change it in Requests. Nothing else changes.
    func releaseManagedAddress() {
        guard isServerAddressManaged else { return }
        // Only an address the person agreed to (or is signed in to) becomes
        // theirs; otherwise it would skip the question as a "typed" one.
        let adopt = isActive || !needsAddressConfirmation
        if adopt, let managed = defaults.string(forKey: Keys.managedServer) {
            defaults.set(managed, forKey: Keys.server)
        }
        defaults.removeObject(forKey: Keys.managedServer)
        isServerAddressManaged = false
        if !adopt {
            serverURL = defaults.string(forKey: Keys.server).flatMap(Self.normalizedServerURL)
        }
    }

    // MARK: Launch

    /// At launch: a stored cookie is checked with the server. A server that
    /// can't be reached keeps the last known account (it's not a sign-out).
    func restore() async {
        // No account: stay off the network entirely.
        guard let serverURL,
              let cookie = credentials.cookie(forKey: Self.cookieKey(for: serverURL)) else { return }
        await refreshPublicSettings()
        let client = SeerrClient(baseURL: serverURL, cookie: cookie)
        do {
            let user = try await client.currentUser()
            signedIn(user, cookie: cookie, client: client, boundTo: serverURL)
        } catch SeerrError.unauthorized {
            guard self.serverURL == serverURL else { return }
            expire()
        } catch {
            guard self.serverURL == serverURL, let id = defaults.object(forKey: Keys.userId) as? Int else { return }
            self.client = client
            state = .signedIn(SeerrUser(
                id: id,
                displayName: defaults.string(forKey: Keys.userName),
                permissions: defaults.object(forKey: Keys.permissions) as? Int
            ))
        }
    }

    // MARK: Sign in

    func signInLocal(email: String, password: String) async {
        guard let serverURL, !refusesUnconfirmedAddress() else { return }
        errorMessage = nil
        let failureState = state.afterFailedSignIn
        state = .signingIn
        let client = SeerrClient(baseURL: serverURL, cookie: nil)
        do {
            let result = try await client.signInLocal(email: email.trimmingCharacters(in: .whitespaces), password: password)
            guard signedIn(result.user, cookie: result.cookie, client: client, boundTo: serverURL, failureState: failureState) else { return }
            setSignedInWithPlex(false)
            await refreshPublicSettings()
        } catch {
            state = failureState
            errorMessage = error.localizedDescription
        }
    }

    /// Step 1 of Plex sign-in: get a PIN. The TV shows its code
    /// (`strong: false`, four characters for plex.tv/link); the phone opens
    /// Plex's sign-in page with it (`strong: true`).
    func beginPlexSignIn(strong: Bool) async -> PlexPin? {
        guard canSignIn, !refusesUnconfirmedAddress() else { return nil }
        errorMessage = nil
        do {
            let pin = try await plexClient.createPin(strong: strong)
            state = .awaitingPlex(code: pin.code)
            return pin
        } catch {
            errorMessage = String(localized: "Couldn't start Plex sign-in. \(error.localizedDescription)")
            return nil
        }
    }

    /// Step 2: wait for the person to link the code, then trade the Plex
    /// token for a Seerr session. Ends on cancel, on expiry (15 minutes), or
    /// on sign-in.
    func completePlexSignIn(pin: PlexPin) async {
        let deadline = ContinuousClock.now + plexPinLifetime
        let token = await plexClient.waitForToken(
            pinId: pin.id, deadline: deadline, interval: pollInterval,
            isWaiting: { self.state == .awaitingPlex(code: pin.code) },
            onCheck: { self.plexPinChecks += 1 }
        )
        if let token {
            // Fill the shared slot so servers and the Watchlist skip their
            // code. Its outcome never changes this sign-in.
            _ = await plexAccount?.adopt(token: token)
            await exchangePlexToken(token)
            return
        }
        if Task.isCancelled { return }
        if state == .awaitingPlex(code: pin.code) {
            state = .notConfigured
            errorMessage = String(localized: "The Plex code expired. Try again.")
        }
    }

    func cancelPlexSignIn() {
        plexWait?.cancel()
        if case .awaitingPlex = state { state = .notConfigured }
    }

    /// The tvOS flow in one call: with a shared Plex account, sign in with
    /// its token and no code; otherwise show a code and wait for it.
    func startPlexCodeSignIn() {
        plexWait?.cancel()
        plexWait = Task {
            if await signInWithSharedPlexAccount() { return }
            guard !Task.isCancelled, let pin = await beginPlexSignIn(strong: false) else { return }
            await completePlexSignIn(pin: pin)
        }
    }

    /// Signs in with the shared Plex account's token, no code. False when
    /// there is no account, or its token turned out revoked (the account is
    /// then signed out locally): the caller falls back to the code. True once
    /// the token was tried, whatever Seerr answered.
    func signInWithSharedPlexAccount() async -> Bool {
        guard canSignIn, !refusesUnconfirmedAddress(),
              let plexAccount, let token = plexAccount.token() else { return false }
        errorMessage = nil
        await exchangePlexToken(token)
        if isActive, errorMessage == nil { return true }
        // Seerr refused it. If plex.tv refuses it too, the token was revoked.
        guard await plexAccount.revalidate() == .rejected else { return true }
        errorMessage = nil
        return false
    }

    func plexWebSignInURL(for pin: PlexPin) -> URL {
        PlexPinClient.webSignInURL(clientIdentifier: plexClientIdentifier, code: pin.code)
    }

    private func exchangePlexToken(_ token: String) async {
        guard let serverURL, !refusesUnconfirmedAddress() else {
            state = .notConfigured
            return
        }
        let failureState = state.afterFailedSignIn
        state = .signingIn
        let client = SeerrClient(baseURL: serverURL, cookie: nil)
        do {
            let result = try await client.signInWithPlex(authToken: token)
            guard signedIn(result.user, cookie: result.cookie, client: client, boundTo: serverURL, failureState: failureState) else { return }
            setSignedInWithPlex(true)
            await refreshPublicSettings()
            if let observer = plexTokenObserver {
                let handOff = Task { @MainActor in await observer(token) }
                #if DEBUG
                lastPlexTokenHandOff = handOff
                #else
                _ = handOff
                #endif
            }
        } catch {
            state = failureState
            errorMessage = (error as? SeerrError) == .invalidCredentials
                ? String(localized: "That Plex account doesn't have access to \(applicationTitle).")
                : error.localizedDescription
        }
    }

    private var plexClient: PlexPinClient { PlexPinClient(clientIdentifier: plexClientIdentifier) }

    /// Stable per install, so plex.tv lists one "Sashimi" device, not one per
    /// sign-in (shared with Connect Plex).
    private var plexClientIdentifier: String { PlexClientIdentity.identifier(defaults: defaults) }

    // MARK: Sign out and expiry

    func signOut() async {
        plexWait?.cancel()
        await client?.logout()
        forget()
        state = .notConfigured
    }

    /// Any request screen hands its errors here. A 401/403 is checked with
    /// `/auth/me` before it counts as a sign-out: Seerr also answers 401
    /// for things like cancelling a request that's no longer pending.
    func handle(_ error: Error) async {
        guard (error as? SeerrError) == .unauthorized, let client else { return }
        do {
            _ = try await client.currentUser()
        } catch SeerrError.unauthorized {
            expire()
        } catch {
            // Unreachable: not evidence of a sign-out.
        }
    }

    func requestsChanged() {
        requestsRevision += 1
    }

    /// Saves a session for `address`, the server the sign-in was sent to.
    /// The address in use can change while a sign-in awaits (the Jellyfin
    /// server sets a new one); a session for the old address is then dropped,
    /// never saved or shown as the new server's.
    @discardableResult
    private func signedIn(_ user: SeerrUser, cookie: String, client: SeerrClient, boundTo address: URL, failureState: SeerrAuthState = .notConfigured) -> Bool {
        guard serverURL == address else {
            logger.warning("Dropped a Seerr sign-in: the request server changed while it was in flight")
            return false
        }
        // A session that can't be kept would look signed in now and be gone
        // next launch: fail the sign-in instead, as the Jellyfin path does.
        guard credentials.setCookie(cookie, forKey: Self.cookieKey(for: address)) else {
            logger.error("Seerr sign-in not kept: the session couldn't be stored")
            state = failureState
            errorMessage = SessionError.credentialStorageFailed.localizedDescription
            return false
        }
        defaults.set(user.id, forKey: Keys.userId)
        defaults.set(user.name, forKey: Keys.userName)
        defaults.set(user.permissions, forKey: Keys.permissions)
        self.client = client
        errorMessage = nil
        state = .signedIn(user)
        logger.info("Signed in to Seerr")
        return true
    }

    private func expire() {
        forget()
        state = .expired
        logger.info("Seerr session expired")
    }

    private func forget() {
        if let serverURL {
            credentials.setCookie(nil, forKey: Self.cookieKey(for: serverURL))
        }
        defaults.removeObject(forKey: Keys.userId)
        defaults.removeObject(forKey: Keys.userName)
        defaults.removeObject(forKey: Keys.permissions)
        client = nil
        setSignedInWithPlex(false)
    }

    private func setSignedInWithPlex(_ value: Bool) {
        signedInWithPlex = value
        if value {
            defaults.set(true, forKey: Keys.signedInWithPlex)
        } else {
            defaults.removeObject(forKey: Keys.signedInWithPlex)
        }
    }
}

// MARK: Server-set addresses

extension SeerrSession {
    func refreshPublicSettings() async {
        guard let serverURL,
              let settings = try? await SeerrClient(baseURL: serverURL, cookie: nil).publicSettings() else { return }
        if let title = settings.applicationTitle, !title.isEmpty {
            applicationTitle = title
            defaults.set(title, forKey: Keys.title)
        }
        partialRequestsEnabled = settings.partialRequestsEnabled ?? true
        localLoginEnabled = settings.localLogin ?? true
    }

    /// Whether an address the Jellyfin server sets may be used at all. The
    /// person's Plex token or Seerr password goes to it, and the Jellyfin
    /// server may be someone else's, so plain http is accepted only when the
    /// address itself proves it is on the local network: a literal private
    /// IPv4 (10/8, 172.16/12, 192.168/16, 127/8), a loopback, unique-local or
    /// link-local IPv6 literal, or a `.local` name. Stricter than
    /// `PlaybackSelection.isLocalServer` on purpose: no single-label names
    /// (a search domain can send them anywhere), no numeric host forms
    /// ("2130706433", "0x7f000001", "010.0.0.1"), and no user info.
    nonisolated static func acceptsServerSetAddress(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "https": return true
        case "http": break
        default: return false
        }
        guard url.user == nil, url.password == nil, let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if host.contains(":") { return isPrivateIPv6Literal(host) }
        if let octets = strictIPv4(host) {
            switch (octets[0], octets[1]) {
            case (10, _), (127, _), (192, 168), (172, 16...31): return true
            default: return false
            }
        }
        // A `.local` (mDNS) name: letters, digits and hyphens only, and not
        // dressed up as an address ("192.168.1.5.local").
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let hostname = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        return host.hasSuffix(".local") && labels.count >= 2
            && labels.allSatisfy { !$0.isEmpty && $0.unicodeScalars.allSatisfy(hostname.contains) }
            && labels.dropLast().contains { $0.contains(where: \.isLetter) }
    }

    /// Four decimal parts, 0-255, no leading zeros (which some resolvers
    /// read as octal).
    nonisolated private static func strictIPv4(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [Int] = []
        for part in parts {
            guard (1...3).contains(part.count), part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber),
                  part == "0" || !part.hasPrefix("0"), let value = Int(part), value <= 255 else { return nil }
            octets.append(value)
        }
        return octets
    }

    /// ::1, fc00::/7 or fe80::/10, and a real IPv6 literal.
    nonisolated private static func isPrivateIPv6Literal(_ host: String) -> Bool {
        var address = in6_addr()
        let bare = host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host
        guard inet_pton(AF_INET6, bare, &address) == 1 else { return false }
        let bytes = withUnsafeBytes(of: address) { Array($0) }
        if bytes == Array(repeating: 0, count: 15) + [1] { return true }
        return bytes[0] & 0xFE == 0xFC || (bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80)
    }

    /// A server-set address the person hasn't agreed to yet: sign-in must
    /// show it and ask first (`confirmServerAddress`), because the Jellyfin
    /// server, not the person, chose where their Plex token or password goes.
    /// An address the person typed needs no question.
    var needsAddressConfirmation: Bool {
        guard isServerAddressManaged, let serverURL else { return false }
        return !confirmedAddresses.contains(Self.confirmationKey(for: serverURL))
    }

    /// The person agreed to sign in to `address`, the one the question
    /// showed. Kept per address, so a different one asks again. Only the
    /// address shown is confirmed: if the server changed the address while
    /// the question was up, this returns false, the new address stays
    /// unconfirmed, and its sign-in is refused until it is asked about too.
    @discardableResult
    func confirmServerAddress(_ address: URL) -> Bool {
        var confirmed = confirmedAddresses
        confirmed.insert(Self.confirmationKey(for: address))
        defaults.set(confirmed.sorted(), forKey: Keys.confirmedAddresses)
        return address == serverURL
    }

    fileprivate var confirmedAddresses: Set<String> {
        Set(defaults.stringArray(forKey: Keys.confirmedAddresses) ?? [])
    }

    fileprivate static func confirmationKey(for url: URL) -> String {
        url.absoluteString.lowercased()
    }

    /// Every path that sends a Plex token or password checks this: the
    /// screens ask first, so reaching it unconfirmed is a bug, never a prompt.
    func refusesUnconfirmedAddress() -> Bool {
        guard needsAddressConfirmation else { return false }
        logger.warning("Refused a Seerr sign-in to an unconfirmed server-set address")
        errorMessage = String(localized: "Confirm the request server before signing in.")
        return true
    }
}

/// The question Settings › Requests asks before the first sign-in to an
/// address the Jellyfin server set (`SeerrSession.needsAddressConfirmation`).
/// Cancel is the default answer.
enum SeerrAddressText {
    static func title(_ url: URL) -> String {
        String(localized: "Sign in to \(displayHost(url))?")
    }

    static func message(_ url: URL) -> String {
        String(localized: "Your Jellyfin server chose this request server. Signing in sends your Plex sign-in or Seerr password to \(displayHost(url)). Only continue if you trust it.")
    }

    /// Host and port, so a look-alike address on another port still shows.
    static func displayHost(_ url: URL) -> String {
        guard let host = url.host else { return url.absoluteString }
        return url.port.map { "\(host):\($0)" } ?? host
    }
}

/// A sign-in waiting on the person's answer to `SeerrAddressText`.
struct PendingSeerrSignIn: Identifiable {
    let id = UUID()
    let address: URL
    let run: @MainActor () -> Void
}
