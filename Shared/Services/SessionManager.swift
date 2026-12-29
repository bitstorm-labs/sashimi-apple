import Foundation
import Combine
import os

private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "SessionManager")

enum LogoutReason {
    case userInitiated
    case sessionExpired
}

enum SessionError: LocalizedError {
    /// The Keychain rejected the access token write. Login is aborted so the
    /// user sees the failure now instead of being silently signed out on the
    /// next launch (restoreSession requires the token to be in the Keychain).
    case credentialStorageFailed
    /// Same server URL + user already saved.
    case duplicateServer
    /// A connection identity change cannot be verified without a password.
    case passwordRequiredForConnectionChange
    /// The server record being edited no longer exists.
    case serverNotFound
    /// The edit form supplied an invalid server address.
    case invalidServerURL
    /// The edit form supplied an empty username.
    case invalidUsername
    /// Plex servers come from the Plex account and have no edit form.
    case serverNotEditable

    var errorDescription: String? {
        switch self {
        case .credentialStorageFailed:
            return String(localized: "Could not save credentials securely. Please try signing in again.")
        case .duplicateServer:
            return String(localized: "That server and user are already added.")
        case .passwordRequiredForConnectionChange:
            return String(localized: "Enter the password to verify the updated server connection.")
        case .serverNotFound:
            return String(localized: "That saved server is no longer available.")
        case .invalidServerURL:
            return String(localized: "Enter a valid http:// or https:// server address.")
        case .invalidUsername:
            return String(localized: "Enter a username.")
        case .serverNotEditable:
            return String(localized: "This Plex server can't be edited. Remove it and add it again from Plex.")
        }
    }
}

/// A saved Jellyfin or Plex server + account. Tokens live in the Keychain
/// (`ServerToken`); everything else persists as JSON in UserDefaults.
struct ServerConfig: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    /// A local-only name chosen by the user. `name` remains Jellyfin's name
    /// (or the host fallback) so clearing an alias restores the server's
    /// natural display name without another network request.
    var nameOverride: String?
    var url: URL
    var username: String
    var userId: String
    /// Missing in saved JSON from before Plex support; decodes as `.jellyfin`.
    var kind: ServerKind
    /// Plex-only details; nil for Jellyfin.
    var plex: PlexServerInfo?
    /// What a Jellyfin server says its own id is, as of the last sign-in. Nil
    /// for one saved before this was kept.
    var jellyfinID: String?

    init(
        id: String,
        name: String,
        url: URL,
        username: String,
        userId: String,
        nameOverride: String? = nil,
        kind: ServerKind = .jellyfin,
        plex: PlexServerInfo? = nil,
        jellyfinID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.nameOverride = nameOverride
        self.url = url
        self.username = username
        self.userId = userId
        self.kind = kind
        self.plex = plex
        self.jellyfinID = jellyfinID
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, nameOverride, url, username, userId, kind, plex, jellyfinID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        nameOverride = try container.decodeIfPresent(String.self, forKey: .nameOverride)
        url = try container.decode(URL.self, forKey: .url)
        username = try container.decode(String.self, forKey: .username)
        userId = try container.decode(String.self, forKey: .userId)
        kind = try container.decodeIfPresent(ServerKind.self, forKey: .kind) ?? .jellyfin
        plex = try container.decodeIfPresent(PlexServerInfo.self, forKey: .plex)
        jellyfinID = try container.decodeIfPresent(String.self, forKey: .jellyfinID)
    }

    /// The id every request for this entry carries (`ServerDeviceID`).
    var sentDeviceId: String { ServerDeviceID.sent(to: id) }

    /// The address for showing on screen: never any user name or password
    /// saved inside it (`https://user:pass@host`).
    var displayAddress: String { Self.displayAddress(url) }

    static func displayAddress(_ url: URL) -> String {
        guard url.user != nil || url.password != nil,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        components.user = nil
        components.password = nil
        return components.string ?? (url.host ?? "")
    }

    /// True when both are Plex servers for the same machine added by the same account.
    func isSamePlexServer(_ other: ServerConfig) -> Bool {
        guard kind == .plex, other.kind == .plex, let mine = plex, let theirs = other.plex else { return false }
        return mine.machineIdentifier == theirs.machineIdentifier && mine.accountUUID == theirs.accountUUID
    }

    /// Only Jellyfin servers have an edit form; a Plex server's address and
    /// account come from plex.tv.
    var isEditable: Bool { kind == .jellyfin }

    var displayName: String {
        let trimmedOverride = nameOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmedOverride.isEmpty ? name : trimmedOverride
    }
}

/// A small async mutex used to serialize changes to JellyfinClient.shared.
/// Main-actor isolation alone is not enough here: every actor hop can suspend
/// and let another task repoint the shared client in the middle of a scope.
private actor AsyncMutex {
    private var isLocked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func lock() async {
        guard isLocked else {
            isLocked = true
            return
        }

        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func unlock() {
        if let next = waiters.first {
            waiters.removeFirst()
            next.resume()
        } else {
            isLocked = false
        }
    }
}

/// Handle returned by a temporary server-client scope. The handle lets a
/// detail route restore the scope it entered from, even when scopes are
/// nested or disappear out of order during a navigation transition.
struct ServerClientScopeToken: Hashable {
    fileprivate let id: UUID

    init(id: UUID = UUID()) {
        self.id = id
    }
}

struct ServerClientScopeStack {
    struct Entry: Equatable {
        let token: ServerClientScopeToken
        var previousScopeToken: ServerClientScopeToken?
        var previousServerID: String?
    }

    struct Removal {
        let entry: Entry
        let wasTop: Bool
    }

    private(set) var entries: [Entry] = []

    var isEmpty: Bool {
        entries.isEmpty
    }

    mutating func begin(previousServerID: String?) -> ServerClientScopeToken {
        let scope = ServerClientScopeToken()
        entries.append(
            Entry(
                token: scope,
                previousScopeToken: entries.last?.token,
                previousServerID: previousServerID
            )
        )
        return scope
    }

    mutating func end(_ scope: ServerClientScopeToken) -> Removal? {
        guard let index = entries.firstIndex(where: { $0.token == scope }) else {
            return nil
        }

        let entry = entries.remove(at: index)
        let wasTop = index == entries.count
        if !wasTop {
            for childIndex in index..<entries.count
                where entries[childIndex].previousScopeToken == entry.token {
                entries[childIndex].previousServerID = entry.previousServerID
                entries[childIndex].previousScopeToken = entry.previousScopeToken
            }
        }

        return Removal(entry: entry, wasTop: wasTop)
    }
}

// SessionManager owns authentication, persistence, and temporary client
// scopes; keeping those transitions together is safer than splitting the
// state machine across unrelated services.
@MainActor
// Session state and its edit transaction stay together so the transaction can
// retain private access to the client configuration and credential lifecycle.
// swiftlint:disable file_length
// swiftlint:disable:next type_body_length
final class SessionManager: ObservableObject {
#if DEBUG
    /// Under hosted unit tests the app's own singleton must not sign in from
    /// whatever session the simulator has saved: it would share
    /// UserDefaults.standard, the Keychain and JellyfinClient.shared with the
    /// tests, and a 401 there logs it out mid-test (deleting keys a test just
    /// wrote). Tests build their own managers.
    /// The opt-in live integration tests (SashimiMobileTests' Siri suite)
    /// still restore the real session.
    static let shared: SessionManager = {
        let info = ProcessInfo.processInfo
        let suppress = suppressesHostedRestore(environment: info.environment, arguments: info.arguments)
        return SessionManager(restoreOnLaunch: !suppress, suppressRestore: suppress)
    }()

    /// True when this process hosts unit tests that did not opt into the live
    /// integration run (`SASHIMI_RUN_LIVE_INT_TESTS=1` or
    /// `--sashimi-run-live-int-tests`, the switches those tests check).
    nonisolated static func suppressesHostedRestore(environment: [String: String], arguments: [String]) -> Bool {
        guard environment["XCTestConfigurationFilePath"] != nil else { return false }
        #if SASHIMI_LIVE_INT_TESTS
        return false
        #else
        let liveOptIn = environment["SASHIMI_RUN_LIVE_INT_TESTS"] == "1"
            || arguments.contains("--sashimi-run-live-int-tests")
        return !liveOptIn
        #endif
    }
#else
    static let shared = SessionManager()
#endif

    @Published private(set) var isAuthenticated = false
    @Published private(set) var currentUser: UserDto?
    /// The signed-in user administers the active server. False until the
    /// server has said so — admin-only UI (channel management) stays hidden
    /// while it is being asked, and on any failure to ask.
    @Published private(set) var isAdministrator = false
    /// The server refused one of the Server dashboard's requests since the
    /// last time it was asked who this user is; the dashboard hides until then.
    @Published private(set) var serverDashboardDenied = false
    @Published private(set) var serverURL: URL?
    @Published private(set) var servers: [ServerConfig] = []
    @Published private(set) var activeServerId: String? {
        // Any activation after launch is the user's (or an intent's own,
        // which re-marks below): the launch-only bookkeeping no longer holds.
        didSet {
            reopenedLastActiveAtLaunch = false
            intentHeldLastActiveServerId = nil
        }
    }
    @Published private(set) var defaultServerId: String?
    /// Changes only when the active server's connection identity changes, so
    /// the app can rebuild content view models without refreshing for aliases.
    @Published private(set) var serverConnectionRevision = 0
    /// Changes when a sign-in gives the active server a new token while its
    /// session goes on. For the remote-control socket alone: the content on
    /// screen stays as it is.
    @Published private(set) var activeTokenRevision = 0
    @Published var logoutReason: LogoutReason?
    /// Set when the user picks a saved server whose token was dropped by a past
    /// session expiry — the UI presents a prefilled re-auth for it. Cleared on
    /// success or cancel.
    @Published var reauthServer: ServerConfig?

    private let serversKey = "servers"
    private let activeServerIdKey = "activeServerId"
    private let defaultServerIdKey = "defaultServerId"

    // Legacy single-server keys (pre multi-server)
    private let userDefaultsServerURLKey = "serverURL"
    private let userDefaultsUserIdKey = "userId"
    /// The unscoped Keychain token slot older builds mirrored the active
    /// Jellyfin server's token into (and pre multi-server builds kept their
    /// only token in). Nothing writes it any more:
    /// `migrateLegacyTokenSlot` moves what an old install left there to the
    /// server-scoped key once, then deletes it (#1063).
    private let keychainAccessTokenKey = "accessToken"
    /// Which saved server last populated the legacy token slot (older
    /// builds). Read once by the slot's migration, then deleted.
    private let legacyTokenServerIDKey = "legacyAccessTokenServerID"
    /// Pre-Keychain builds stored the token in plaintext under this key.
    private let legacyUserDefaultsTokenKey = "accessToken"

    private let clientConfigurationMutex = AsyncMutex()
    /// The servers an edit is signing in anew, once per edit.
    private var serversBeingEdited: [String] = []
    weak var offlinePositions: (any OfflinePositionKeeping)?
    /// Coalesces app-start restoration with App Intent readiness. An intent
    /// can arrive before the root view's task has finished restoring the
    /// persisted server and credentials, so both entry points must await the
    /// same operation instead of inspecting partially loaded state.
    private var sessionRestoreTask: Task<Void, Never>?
    private var hasCompletedInitialRestore = false
    /// The app's own UI has shown this session (`restoreSessionForApp`).
    /// Until then an App Intent may move it to the default server (#958).
    private var sessionShownInApp = false
    /// The launch restore reopened the last active server, not the default.
    private var reopenedLastActiveAtLaunch = false
    /// An intent put the session on the default server in a process the app
    /// never showed: the server the app reopens next is still this one, so
    /// it is what gets saved as active.
    private var intentHeldLastActiveServerId: String?
    /// The intent's move onto the default server while it runs; the app's
    /// root awaits it before deciding which server to show. Tests await it.
    private(set) var intentMoveTask: Task<Void, Never>?
    /// The user picked a server (switch, sign-in, add): an intent's move and
    /// the app's switch-back never override that.
    private var userChoseServer = false
    /// The server currently configured in JellyfinClient.shared. This is
    /// deliberately separate from activeServerId because a detail route can
    /// temporarily use another saved server without changing app chrome.
    private var configuredServerID: String?
    /// The signed-in account the shared Watchlist store belongs to. Temporary
    /// server scopes and Add Server probes don't change it.
    private var watchlistSessionServerID: String?
    private var clientScopeStack = ServerClientScopeStack()
    /// `activate` calls that haven't finished.
    private var activationsUnderWay = 0
    /// Bumped on every activation and sign-out, so a policy lookup that
    /// returns after the user switched servers cannot grant the new server's
    /// session the old one's admin rights.
    private var policyGeneration = 0
    /// The teardown the last `logout` started; tests await it so it can't
    /// land in the next test.
    private(set) var pendingTeardown: Task<Void, Never>?
    /// The last server-side sign-out (`revokeServerSession`); tests await it.
    private(set) var lastSessionRevocation: Task<Void, Never>?

    // MARK: Plex

    /// The active Plex server's client. Nil whenever the active server is
    /// Jellyfin or nobody is signed in, so `currentClient` falls back to
    /// `JellyfinClient.shared` itself.
    private var activePlexClient: PlexClient?
    /// A Plex server plex.tv no longer lists for this account ("no longer
    /// shared with you"). The UI shows it and calls `dismissPlexServerUnavailable()`.
    @Published private(set) var plexServerUnavailable: ServerConfig?
    /// The name of a server that signing in again added as its own entry,
    /// because it was with another Plex account. The UI says so once.
    @Published var plexServerAddedSeparately: String?
    /// Seam for tests; the default builds a `PlexClient` for the saved server.
    var plexClientFactory: (ServerConfig, String) -> PlexClient = SessionManager.makePlexClient
    /// Seam for tests. Nil (the app) builds a picker per server whose probe is
    /// that server's authenticated `/identity`.
    var plexConnectionPicker: PlexConnectionPicker?
    private var plexLocalLookupAt: Date?
    /// The lookup under way, for tests to await.
    private(set) var plexLocalLookup: Task<Void, Never>?
    private var plexAccountStoreOverride: PlexAccountStore?
    /// The one Plex account token's store. Tests swap in an in-memory one.
    var plexAccountStore: PlexAccountStore {
        get { plexAccountStoreOverride ?? .shared }
        set { plexAccountStoreOverride = newValue }
    }
    /// Clock for the failure debounce; tests move it.
    var plexNow: () -> Date = Date.init
    /// Saves a server's token; tests make it fail.
    var saveCredential: (String, ServerConfig) -> Bool = { ServerToken.save($0, for: $1) }
    /// Saves the device id (value, server id) that goes with a token; tests make it fail.
    var saveDeviceID: (String, String) -> Bool = { ServerDeviceID.save($0, for: $1) }
    /// The saved list; tests make it fail.
    var encodeServers: ([ServerConfig]) -> Data? = { try? JSONEncoder().encode($0) }
    /// Whether the Keychain can be read; tests say no.
    var keychainAnswers: () -> Bool = {
        if case .unavailable = KeychainHelper.lookup(forKey: "accessToken") { return false }
        return true
    }
    /// The launch re-resolve running behind the activation; tests await or
    /// cancel it.
    private(set) var plexLaunchResolveTask: Task<Void, Never>?
    /// How long the background connection refresh waits for plex.tv
    /// (settable so tests needn't wait 5 s).
    var plexTVRefreshDeadline: Duration = .seconds(5)

    /// When each "serverID|failure" was last handled, for the 30 s debounce.
    private var plexFailureHandledAt: [String: Date] = [:]

    var activeServer: ServerConfig? {
        servers.first(where: { $0.id == activeServerId })
    }

    var defaultServer: ServerConfig? {
        servers.first(where: { $0.id == defaultServerId })
    }

    /// The server Siri and Shortcuts read by default: the default server, or
    /// the first Jellyfin server while the default is a Plex one.
    var defaultJellyfinServer: ServerConfig? {
        if let defaultServer, defaultServer.kind == .jellyfin { return defaultServer }
        return servers.first { $0.kind == .jellyfin }
    }

    var shouldShowDefaultServerBadge: Bool {
        servers.count > 1
    }

    func isDefaultServer(_ id: String) -> Bool {
        defaultServerId == id
    }

    func shouldShowSetAsDefault(for id: String) -> Bool {
        servers.count > 1 && !isDefaultServer(id)
    }

    /// Set as Default in the server list itself, for a server with no edit
    /// form to offer it (Plex, #958), wherever the edit form would.
    func shouldOfferSetAsDefaultInList(for server: ServerConfig) -> Bool {
        !server.isEditable && shouldShowSetAsDefault(for: server.id)
    }

    /// The root content identity. Switching servers already changes the first
    /// component; editing an active URL or credential changes the revision.
    var activeSessionIdentity: String {
        "\(activeServerId ?? "none"):\(serverConnectionRevision)"
    }

    /// The session a remote-control socket belongs to, nil while signed out
    /// (#723). A new value means the old socket speaks for the wrong session.
    /// Nil too on a server without remote control (Plex): no socket.
    var remoteControlIdentity: String? {
        Self.remoteControlIdentity(isAuthenticated: isAuthenticated,
                                   session: "\(activeSessionIdentity):\(activeTokenRevision)",
                                   capabilities: activeCapabilities)
    }

    /// The active server's own client: `JellyfinClient.shared` may be on
    /// another server just now, for a title page (`beginServerScope`).
    var remoteControlClient: JellyfinClient? { activeServerId.flatMap(makeClient) }

    static func remoteControlIdentity(isAuthenticated: Bool, session: String,
                                      capabilities: ServerCapabilities) -> String? {
        isAuthenticated && capabilities.remoteControl ? session : nil
    }

#if DEBUG
    /// The production singleton uses the private initializer below. This
    /// debug-only initializer lets the hosted unit-test target create an
    /// isolated manager without competing with the app's singleton session.
    /// `suppressRestore` marks the launch restore as done without running it,
    /// so neither launch nor a later `restoreSession()` loads a saved session.
    init(
        restoreOnLaunch: Bool = true,
        initialServers: [ServerConfig] = [],
        initialActiveServerId: String? = nil,
        initialDefaultServerId: String? = nil,
        suppressRestore: Bool = false
    ) {
        servers = initialServers
        activeServerId = initialActiveServerId
        defaultServerId = initialDefaultServerId
        hasCompletedInitialRestore = suppressRestore || (!restoreOnLaunch && !initialServers.isEmpty)
        guard restoreOnLaunch, !suppressRestore else { return }
        beginSessionRestore()
    }
#else
    private init() {
        beginSessionRestore()
    }
#endif

    // MARK: - Persistence

    /// The saved servers, also before the launch restore has loaded them.
    /// Nil if there is no saved list, or one that can't be read: neither says
    /// that a server was removed (that saves a list without it).
    var savedServers: [ServerConfig]? {
        servers.isEmpty ? readServers() : servers
    }

    private func readServers() -> [ServerConfig]? {
        guard let data = UserDefaults.standard.data(forKey: serversKey) else { return nil }
        do {
            return try JSONDecoder().decode([ServerConfig].self, from: data)
        } catch {
            logger.error("Could not decode saved server metadata: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func loadServers() {
        if let saved = readServers() {
            servers = saved
            // Not for an empty list: that could be one that lost its servers.
            if !saved.isEmpty {
                ServerDeviceID.forgetAll(except: saved)
                ServerToken.forgetAll(except: saved)
            }
        }
        activeServerId = UserDefaults.standard.string(forKey: activeServerIdKey)
        defaultServerId = UserDefaults.standard.string(forKey: defaultServerIdKey)
    }

    @discardableResult
    private func saveServers() -> Bool {
        guard let data = encodeServers(servers) else {
            logger.error("Could not encode saved server metadata")
            return false
        }
        UserDefaults.standard.set(data, forKey: serversKey)
        UserDefaults.standard.set(intentHeldLastActiveServerId ?? activeServerId, forKey: activeServerIdKey)
        UserDefaults.standard.set(defaultServerId, forKey: defaultServerIdKey)
        // The image pipeline's credential snapshot is built from this list.
        SashimiImagePipeline.credentialsChanged()
        return true
    }

    /// Repairs installs that predate the persisted default-server setting or
    /// contain a default ID for a server that is no longer saved. Existing
    /// active-server state is the least surprising migration choice; new
    /// installs fall back to the first saved server.
    @discardableResult
    private func ensureDefaultServer(preferFirstSavedServer: Bool = false) -> Bool {
        guard let currentDefaultID = defaultServerId else {
            let candidate = preferFirstSavedServer ? servers.first : (activeServer ?? servers.first)
            guard let candidate else { return false }
            defaultServerId = candidate.id
            return true
        }

        guard servers.contains(where: { $0.id == currentDefaultID }) else {
            defaultServerId = (preferFirstSavedServer ? servers.first : (activeServer ?? servers.first))?.id
            return true
        }

        return false
    }

    /// Rebuild active content after a successful URL or credential change.
    /// Alias-only edits intentionally leave this untouched.
    func markActiveConnectionChanged() {
        serverConnectionRevision += 1
    }

    /// The saved server's own token (`ServerToken`).
    func token(for server: ServerConfig) -> String? {
        ServerToken.get(for: server)
    }

    /// The client whose URL, token, and user ID are permanently tied to one
    /// saved server. Playback and retry code uses this instead of
    /// temporarily repointing `JellyfinClient.shared`, which could otherwise
    /// send a delayed report to whichever server a different route selected.
    ///
    /// One client per server, shared by every caller (`ScopedJellyfinClients`):
    /// a new one per call leaked its URLSessions (#999). It is rebuilt when
    /// the server's address or token changes and closed when the server is
    /// removed or signed out.
    func makeClient(for serverID: String) -> JellyfinClient? {
        guard let server = servers.first(where: { $0.id == serverID }),
              server.kind == .jellyfin,
              let token = token(for: server) else {
            return nil
        }
        return ScopedJellyfinClients.client(
            serverID: server.id,
            url: server.url,
            token: token,
            userId: server.userId,
            deviceId: server.sentDeviceId
        )
    }

    /// The Keychain calls the legacy slot's migration makes. Tests substitute
    /// failures the simulator's Keychain cannot produce.
    struct LegacySlotKeychain {
        var lookup: (String) -> KeychainHelper.Lookup
        var lookupToken: (ServerConfig) -> ServerToken.Lookup
        var save: (String, ServerConfig) -> Bool
        var delete: (String) -> Bool

        static let live = LegacySlotKeychain(
            lookup: { KeychainHelper.lookup(forKey: $0) },
            lookupToken: { ServerToken.lookup(for: $0) },
            save: { ServerToken.save($0, for: $1) },
            delete: { KeychainHelper.delete(forKey: $0) }
        )
    }

    /// Older builds mirrored the active Jellyfin server's token into one
    /// unscoped Keychain slot, and read it back as a fallback for the active
    /// server. Runs at launch restore, before anything reads a token:
    /// the slot's token moves to its owner's server-scoped key when that key
    /// is empty, then the slot and its owner marker are deleted. A scoped
    /// token already there wins (the slot was only ever a copy of it). A token
    /// with no provable owner is deleted unused, as the old fallback would
    /// never have sent it either.
    ///
    /// Nothing is lost to a failure, and the next launch tries again: a
    /// Keychain that cannot answer (before first unlock, a background
    /// launch) changes nothing; a failed scoped save keeps the slot; the
    /// owner marker goes only once the slot is gone. With no saved servers
    /// the slot is left to `migrateLegacySession`, which may still need it.
    func migrateLegacyTokenSlot(keychain: LegacySlotKeychain = .live) {
        guard !servers.isEmpty else { return }
        // A pre-Keychain plaintext copy outlives a migrated session only if a
        // past scrub was interrupted; it is never read once servers exist.
        UserDefaults.standard.removeObject(forKey: legacyUserDefaultsTokenKey)
        let legacyToken: String
        switch keychain.lookup(keychainAccessTokenKey) {
        case .found(let token):
            legacyToken = token
        case .notFound:
            UserDefaults.standard.removeObject(forKey: legacyTokenServerIDKey)
            return
        case .unavailable:
            logger.error("Keychain unavailable; the legacy credential migration waits for the next launch")
            return
        }
        if let owner = legacyTokenOwner() {
            switch keychain.lookupToken(owner) {
            case .found, .forAnother:
                break
            case .notFound:
                guard keychain.save(legacyToken, owner) else {
                    logger.error("Could not move the legacy credential to its server; will retry next launch")
                    return
                }
                logger.info("Moved the legacy credential to its server-scoped key")
            case .unavailable:
                logger.error("Keychain unavailable; the legacy credential migration waits for the next launch")
                return
            }
        }
        guard keychain.delete(keychainAccessTokenKey) else {
            logger.error("Could not delete the legacy credential; will retry next launch")
            return
        }
        UserDefaults.standard.removeObject(forKey: legacyTokenServerIDKey)
    }

    /// The saved Jellyfin server the legacy slot's token belongs to: the one
    /// the owner marker names, else (installs from before the marker) the
    /// active server when `legacyTokenBelongsTo` can prove it.
    private func legacyTokenOwner() -> ServerConfig? {
        let candidate: ServerConfig?
        if let markedID = UserDefaults.standard.string(forKey: legacyTokenServerIDKey) {
            candidate = servers.first { $0.id == markedID }
        } else {
            candidate = activeServer.flatMap { legacyTokenBelongsTo($0) ? $0 : nil }
        }
        guard let candidate, candidate.kind == .jellyfin else { return nil }
        return candidate
    }

    /// Installs from before the owner marker can only be migrated when the
    /// old server identity is still present and agrees with the saved
    /// account. Never infer ownership from "active" alone once more than one
    /// server is saved; the global token may belong to any of them.
    private func legacyTokenBelongsTo(_ server: ServerConfig) -> Bool {
        guard servers.count == 1,
              let legacyURLString = UserDefaults.standard.string(forKey: userDefaultsServerURLKey),
              let legacyURL = URL(string: legacyURLString),
              let legacyUserID = UserDefaults.standard.string(forKey: userDefaultsUserIdKey),
              legacyUserID == server.userId else {
            return false
        }

        return legacyURL.scheme?.caseInsensitiveCompare(server.url.scheme ?? "") == .orderedSame
            && legacyURL.host?.caseInsensitiveCompare(server.url.host ?? "") == .orderedSame
            && (legacyURL.port ?? defaultPort(for: legacyURL)) == (server.url.port ?? defaultPort(for: server.url))
    }

    private func defaultPort(for url: URL) -> Int? {
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    // MARK: - Session lifecycle

    /// Restores the persisted launch session once and coalesces callers that
    /// arrive while that restore is in flight. Later view/window lifecycles
    /// must not repeat the launch-server selection over a warm session.
    func restoreSession() async {
        if let sessionRestoreTask {
            await sessionRestoreTask.value
            return
        }
        guard !hasCompletedInitialRestore else { return }

        beginSessionRestore()
        await sessionRestoreTask?.value
    }

    /// The app's root view: restores the launch session (the last active
    /// server) and claims it, so a later App Intent leaves it alone. A
    /// session an intent cold-started on the default server goes back to the
    /// last active server now that the app shows it.
    func restoreSessionForApp() async {
        sessionShownInApp = true
        await restoreSession()
        // An intent's move onto the default server may be mid-activation.
        await intentMoveTask?.value
        guard !userChoseServer, let heldID = intentHeldLastActiveServerId,
              let held = servers.first(where: { $0.id == heldID }), token(for: held) != nil else {
            intentHeldLastActiveServerId = nil
            return
        }
        // This also marks userChoseServer, harmlessly: the move has finished
        // (awaited above) and an intent never moves a session the app shows.
        await switchServer(to: heldID)
    }

    /// The user is choosing a server: recorded before anything suspends,
    /// then an intent's move in flight is let finish (it stands down).
    private func noteUserChoseServer() async {
        userChoseServer = true
        await intentMoveTask?.value
    }

    /// App Intents may run before SwiftUI's root view exists. Siri and
    /// Shortcuts use the default server (#958): once the launch restore is
    /// done (the singleton starts it as it is created, so one path covers
    /// every start), a session it put on the last active server is moved
    /// onto the default, without changing which server the app reopens. A
    /// session the app is showing is left alone.
    func restoreSessionForIntent() async {
        if let sessionRestoreTask {
            await sessionRestoreTask.value
        } else if !hasCompletedInitialRestore {
            beginSessionRestore()
            await sessionRestoreTask?.value
        }
        await moveIntentSessionToDefaultServer()
    }

    /// Only for a session no one has seen yet that launch put on the last
    /// active server; the default server must have a credential.
    private func moveIntentSessionToDefaultServer() async {
        if let intentMoveTask {
            await intentMoveTask.value
            return
        }
        guard !sessionShownInApp, !userChoseServer, reopenedLastActiveAtLaunch, let lastActiveID = activeServerId,
              let server = defaultServer, server.id != lastActiveID,
              let token = token(for: server) else { return }
        // Held before the activation suspends: the app's root may claim the
        // session meanwhile, and it reads this to go back.
        intentHeldLastActiveServerId = lastActiveID
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.activateSaved(server, token: token)
            if self.userChoseServer {
                // The user picked a server meanwhile: put the client back on
                // the one still published, and let their pick proceed.
                self.intentHeldLastActiveServerId = nil
                if let current = self.activeServer, let currentToken = self.token(for: current) {
                    await self.activateSaved(current, token: currentToken)
                    // Activating the default cancelled a Plex re-pick.
                    if current.kind == .plex { self.startPlexLaunchReresolve(serverID: current.id) }
                }
                // Both activations emptied the Watchlist and Wrapped; if the
                // user's action leaves this server active (a tap on it, a
                // failed sign-in), only a new session identity reloads them.
                self.markActiveConnectionChanged()
                return
            }
            let held = self.intentHeldLastActiveServerId
            self.activeServerId = server.id
            self.intentHeldLastActiveServerId = held
            if server.kind == .plex { self.startPlexLaunchReresolve(serverID: server.id) }
        }
        intentMoveTask = task
        await task.value
        intentMoveTask = nil
    }

    private func beginSessionRestore() {
        guard sessionRestoreTask == nil else { return }

        sessionRestoreTask = Task { @MainActor [weak self] in
            await self?.performRestoreSession()
            self?.hasCompletedInitialRestore = true
            self?.sessionRestoreTask = nil
        }
    }

    private func performRestoreSession() async {
        loadServers()

        // Migrate the legacy single-server session into the list once.
        if servers.isEmpty {
            migrateLegacySession()
        }
        migrateLegacyTokenSlot()

        var persistenceChanged = ensureDefaultServer()

        guard let server = launchServer() else {
            if activeServerId != nil {
                activeServerId = nil
                persistenceChanged = true
            }
            // Never an empty list over one that couldn't be read.
            if persistenceChanged, savedServers != nil || UserDefaults.standard.data(forKey: serversKey) == nil {
                saveServers()
            }
            reauthServer = nil
            return
        }
        if activeServerId != server.id {
            activeServerId = server.id
            persistenceChanged = true
        }
        if persistenceChanged {
            saveServers()
        }

        // Keep missing non-active credentials visible in diagnostics as well.
        // They remain selectable in Settings and can be re-authenticated, but
        // a multi-server search must never make the omission look like an
        // empty Jellyfin catalog.
        for savedServer in servers where savedServer.id != server.id {
            if token(for: savedServer) == nil {
                logger.error(
                    "Saved server has no readable access token: \(savedServer.url.host ?? "unknown", privacy: .private(mask: .hash))"
                )
            }
        }

        guard let token = token(for: server) else {
            // Keep the saved server visible and prefill its address/user in the
            // auth form. A missing token is a re-authentication case, not a
            // reason to make the user configure the server from scratch.
            reauthServer = server
            logger.error("Session restore could not read the saved access token; re-authentication required")
            return
        }
        reauthServer = nil
        reopenedLastActiveAtLaunch = server.id != defaultServerId
        await activateSaved(server, token: token)
        if server.kind == .plex { startPlexLaunchReresolve(serverID: server.id) }
    }

    /// Activates a saved server the way launch does: a Plex server at its
    /// last good address (the caller starts its re-resolve).
    private func activateSaved(_ server: ServerConfig, token: String) async {
        if server.kind == .plex {
            await activate(plexServerAtLastGoodAddress(server), token: token)
        } else {
            plexLaunchResolveTask?.cancel()
            await activate(server, token: token)
        }
    }

    /// The server launch reopens (#958): the last active one while it is
    /// still saved and has a credential, else the default server. Siri,
    /// Shortcuts and actions without a server keep using the default server.
    private func launchServer() -> ServerConfig? {
        if let lastActive = activeServer,
           token(for: lastActive) != nil {
            return lastActive
        }
        return defaultServer
    }

    /// Pre multi-server builds stored one server across three UserDefaults
    /// keys + one Keychain entry (with an even older plaintext fallback).
    private func migrateLegacySession() {
        guard let urlString = UserDefaults.standard.string(forKey: userDefaultsServerURLKey),
              let url = URL(string: urlString),
              let userId = UserDefaults.standard.string(forKey: userDefaultsUserIdKey) else { return }

        var token = KeychainHelper.get(forKey: keychainAccessTokenKey)
        if token == nil, let legacy = UserDefaults.standard.string(forKey: legacyUserDefaultsTokenKey) {
            token = legacy
        }
        guard let token else { return }

        let config = ServerConfig(
            id: UUID().uuidString,
            name: url.host ?? "Jellyfin",
            url: url,
            username: UserDefaults.standard.string(forKey: "userName") ?? "User",
            userId: userId
        )
        guard ServerToken.save(token, for: config) else {
            logger.error("Keychain save failed while migrating legacy session; will retry next launch")
            return
        }
        servers = [config]
        activeServerId = config.id
        defaultServerId = config.id
        saveServers()

        // Scrub every legacy copy only after the new entry is durable.
        UserDefaults.standard.removeObject(forKey: userDefaultsServerURLKey)
        UserDefaults.standard.removeObject(forKey: userDefaultsUserIdKey)
        UserDefaults.standard.removeObject(forKey: legacyUserDefaultsTokenKey)
        KeychainHelper.delete(forKey: keychainAccessTokenKey)
        logger.info("Migrated legacy single-server session to multi-server store")
    }

    private func activate(_ server: ServerConfig, token: String) async {
        activationsUnderWay += 1
        defer { activationsUnderWay -= 1 }
        // Another account: the Watchlist forgets the last one's list, card,
        // Plex link and any held Plex token, and Wrapped its year and open
        // story, before a view can read them.
        if watchlistSessionServerID != server.id {
            WatchlistStore.shared.reset()
            WrappedStore.shared.reset()
            watchlistSessionServerID = server.id
        }
        if server.kind == .plex {
            await activatePlex(server, token: token)
            return
        }
        await dropPlexClient()
        // Keep the legacy single-server keys in sync for unscoped legacy routes
        // that still read them directly. Multi-server downloads, subtitles, and
        // scoped artwork resolve their own server URL and token explicitly, so
        // beginning a temporary server scope does not touch this mirror; ending
        // the outermost scope re-mirrors the restored server, and a Plex server
        // never mirrors (the keys only describe a Jellyfin server).
        await clientConfigurationMutex.lock()
        // Read again: a sign-in may have replaced it while this waited.
        await configureClient(for: server, token: self.token(for: server) ?? token, mirrorDefaults: true)
        await clientConfigurationMutex.unlock()
        // Measure the connection in the background so the first play uses a
        // bandwidth-appropriate Auto bitrate (no stall on remote links). Runs
        // on every activation — login, restore, server switch — and retries
        // internally, so one failed probe no longer stands for the session.
        await JellyfinClient.shared.startBandwidthMeasurement()

        self.serverURL = server.url
        self.currentUser = UserDto(id: server.userId, name: AccountName.shown(server.username), serverID: nil, primaryImageTag: nil)
        self.isAuthenticated = true
        refreshAdministratorFlag(for: server)
    }

    /// Ask the server whether this user administers it. Runs on every
    /// activation — sign-in, session restore, server switch — through a
    /// client bound to that server, so a temporary server scope elsewhere in
    /// the app cannot answer for the wrong one.
    private func refreshAdministratorFlag(for server: ServerConfig) {
        policyGeneration += 1
        let generation = policyGeneration
        isAdministrator = false
        serverDashboardDenied = false
        guard let client = makeClient(for: server.id) else { return }
        Task { @MainActor [weak self] in
            let user = try? await client.getUser(userId: server.userId)
            guard let self, self.policyGeneration == generation else { return }
            self.isAdministrator = user?.policy?.isAdministrator ?? false
        }
    }

    private func clearAdministratorFlag() {
        policyGeneration += 1
        isAdministrator = false
        serverDashboardDenied = false
    }

    /// The server refused an administrator's request in `session`
    /// (`editingIdentity`): whoever is signed in is no administrator any more.
    func noteAdministratorRefused(session: String) {
        guard session == editingIdentity else { return }
        policyGeneration += 1
        isAdministrator = false
    }

    /// Who edits titles on which server: a new value means somebody else.
    var editingIdentity: String { "\(activeSessionIdentity):\(currentUser?.id ?? "")" }

    /// A Server dashboard request came back 401/403: stop offering it.
    func noteServerDashboardDenied() {
        serverDashboardDenied = true
    }

    // MARK: - Add / switch / remove

    /// Signs into a server and ADDS it to the saved list (making it active).
    func login(serverURL: URL, username: String, password: String) async throws {
        try await signIn(to: serverURL) {
            try await Self.passwordSignIn(on: $0, at: serverURL, username: username, password: password)
        }
    }

    /// Signs in with an approved Quick Connect request. After the token
    /// exchange this is the password path exactly: same Keychain token, saved
    /// server and active user, so nothing afterwards can tell them apart.
    /// `deviceId` is the one the code was asked for with.
    func loginWithQuickConnect(serverURL: URL, secret: String, deviceId: String) async throws {
        try await signIn(to: serverURL) { client in
            let result = try await Self.attempt(on: client, at: serverURL, deviceId: deviceId) {
                try await client.authenticateWithQuickConnect(secret: secret)
            }
            return (result, deviceId)
        }
    }

    /// A token as the server issued it: to this id, at this address, for this user.
    private struct IssuedToken {
        let token: String
        let deviceId: String
        let url: URL
        let userId: String
        /// What the server says its own id is, when it was asked.
        var serverID: String?
    }

    /// What a new token took the place of, to end it or put it back.
    private struct ReplacedCredential {
        let server: ServerConfig
        let token: String?
        let deviceId: String?

        var issued: IssuedToken? {
            token.map {
                IssuedToken(token: $0, deviceId: deviceId ?? JellyfinClient.installDeviceId(), url: server.url, userId: server.userId)
            }
        }

        func putBack() -> Bool {
            let id = deviceId.map { ServerDeviceID.save($0, for: server.id) }
            if deviceId == nil { ServerDeviceID.forget(server.id) }
            let saved = token.map { ServerToken.save($0, for: server) } ?? ServerToken.delete(serverID: server.id)
            return saved && id != false
        }
    }

    /// Runs on a client of its own: the shared one keeps serving the live
    /// session until the new one is ready (#1105).
    ///
    /// It ends no other entry's session (#1109). What is no longer needed is
    /// ended here: the entry's old token once the new one is in use, or the
    /// new one if it isn't kept.
    private func signIn(
        to serverURL: URL,
        authenticate: (JellyfinClient) async throws -> (result: AuthenticationResult, deviceId: String)
    ) async throws {
        await noteUserChoseServer()
        // No token is asked for that couldn't be saved.
        guard keychainAnswers() else { throw SessionError.credentialStorageFailed }
        let tapped = reauthServer?.id
        let candidate = JellyfinClient()
        defer { Task { await candidate.close() } }
        let (result, deviceId) = try await authenticate(candidate)
        let issued = IssuedToken(token: result.accessToken, deviceId: deviceId, url: serverURL, userId: result.user.id, serverID: result.serverId)
        do {
            try await saveSignIn(issued, username: result.user.name, tapped: tapped, candidate: candidate)
        } catch {
            // Thrown only before the token is saved.
            await giveUp(issued)
            throw error
        }
        await LiveQuickConnectService.shared.signedIn()
    }

    /// With an id of its own, so that it ends no other entry's session. An
    /// account limited to certain devices is tried once more with the
    /// install's id. Only after a 403: a wrong password (401) is never sent
    /// again.
    private static func passwordSignIn(
        on client: JellyfinClient, at serverURL: URL, username: String, password: String
    ) async throws -> (result: AuthenticationResult, deviceId: String) {
        func signIn(as deviceId: String) async throws -> (result: AuthenticationResult, deviceId: String) {
            let result = try await attempt(on: client, at: serverURL, deviceId: deviceId) {
                try await client.authenticate(username: username, password: password)
            }
            return (result, deviceId)
        }
        do {
            return try await signIn(as: ServerDeviceID.fresh())
        } catch JellyfinError.signInNotAllowed {
            do {
                return try await signIn(as: JellyfinClient.installDeviceId())
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // The first answer says more than a second one that got lost.
                throw JellyfinError.signInNotAllowed
            }
        }
    }

    /// Backing out doesn't stop a sign-in the server already has: its answer
    /// is the token to end. At most `SignInNetworking.budget`.
    private static func attempt(
        on client: JellyfinClient, at serverURL: URL, deviceId: String,
        _ signIn: @escaping @Sendable () async throws -> AuthenticationResult
    ) async throws -> AuthenticationResult {
        await client.configure(serverURL: serverURL, deviceId: deviceId)
        try Task.checkCancellation()
        return try await Task { try await signIn() }.value
    }

    /// Saves a new token and its id for `server`, in the place of what
    /// `current`, the same entry as it is saved now, has. Both or neither;
    /// the caller saves the list after it, without a pause. The order matters:
    /// the id, the token, the list (the tests stop after each).
    private func save(_ issued: IssuedToken, for server: ServerConfig, replacing current: ServerConfig) throws -> ReplacedCredential {
        let oldToken = ServerToken.lookup(for: current), oldID = ServerDeviceID.lookup(current.id)
        if case .unavailable = oldID { throw SessionError.credentialStorageFailed }
        guard oldToken != .unavailable, saveDeviceID(issued.deviceId, server.id) else { throw SessionError.credentialStorageFailed }

        var token: String?, deviceId: String?
        if case .found(let found) = oldToken { token = found }
        if case .found(let found) = oldID { deviceId = found }
        guard saveCredential(issued.token, server) else {
            logger.error("Could not save the token of a new sign-in")
            // The token item is as it was.
            if let deviceId { _ = ServerDeviceID.save(deviceId, for: server.id) } else { ServerDeviceID.forget(server.id) }
            throw SessionError.credentialStorageFailed
        }
        return ReplacedCredential(server: current, token: token, deviceId: deviceId)
    }

    /// Ends a session nothing here uses any more: one try, at the address that
    /// issued it, on a client of its own, so the entry's new one stays open.
    /// Nobody waits for it. Not while a saved server has the same token, or
    /// might have it.
    private func endSession(_ issued: IssuedToken?) {
        guard let issued, !isHeld(issued.token) else { return }
        let client = JellyfinClient.pinned(
            serverURL: issued.url, accessToken: issued.token, userId: issued.userId, deviceId: issued.deviceId)
        lastSessionRevocation = Task {
            await client.revokeSession()
            await client.close()
        }
    }

    /// A new token that isn't kept. One issued to the id an entry has there
    /// takes the place of that entry's token, so the entry takes it over. Any
    /// other is ended.
    private func giveUp(_ issued: IssuedToken?) async {
        guard let issued else { return }
        let takers = servers.filter {
            $0.kind == .jellyfin && $0.url == issued.url && $0.userId == issued.userId
                && token(for: $0) != nil && hasID($0, issued.deviceId) && saveCredential(issued.token, $0)
        }
        endSession(issued)
        for server in takers { await refreshLiveToken(of: server) }
    }

    /// False when the Keychain can't say.
    private func hasID(_ server: ServerConfig, _ deviceId: String) -> Bool {
        switch ServerDeviceID.lookup(server.id) {
        case .found(let own): own == deviceId
        case .notFound: deviceId == JellyfinClient.installDeviceId()
        case .unavailable: false
        }
    }

    /// Whether a saved server besides `serverID` has this token, or the
    /// Keychain can't say.
    private func isHeld(_ token: String, besides serverID: String? = nil) -> Bool {
        servers.contains { $0.id != serverID && $0.kind == .jellyfin && ServerToken.mayHold(token, serverID: $0.id) }
    }

    /// Puts the shared client on a server's newly saved token if it is on that
    /// server, active or only scoped to, and changes nothing else. Not
    /// `activate`: the user may have signed out or switched servers by now.
    /// Whoever points the client at it next reads the saved token.
    private func refreshLiveToken(of server: ServerConfig) async {
        await clientConfigurationMutex.lock()
        if isAuthenticated, configuredServerID == server.id, let token = token(for: server) {
            await configureClient(for: server, token: token, mirrorDefaults: false)
        }
        await clientConfigurationMutex.unlock()
        // The open socket belongs to the token that was replaced.
        if isAuthenticated, activeServerId == server.id { activeTokenRevision += 1 }
    }

    /// A request sent with `token` got a 401. That ends the session only if it
    /// is the active one's current token: not another saved server's, and not
    /// one a new sign-in has replaced, which is ended after it (#1105).
    func serverRefused(token: String?, serverURL: URL) async {
        func isCurrent() -> Bool {
            guard self.serverURL == serverURL else { return false }
            // Its new sign-in is on the way: no sign-out from under the form.
            if let activeServerId, serversBeingEdited.contains(activeServerId) { return false }
            guard let current = activeServer.flatMap({ self.token(for: $0) }) else { return true }
            return current == token
        }
        guard isCurrent() else { return }
        logout(reason: .sessionExpired, refused: token)
    }

    /// Persists a fresh sign-in and activates it — shared by every way of
    /// signing in. Throws only while nothing is saved.
    private func saveSignIn(_ issued: IssuedToken, username: String, tapped: String?, candidate: JellyfinClient) async throws {
        try Task.checkCancellation()

        if ensureDefaultServer() {
            saveServers()
        }

        var serverName = issued.url.host ?? "Jellyfin"
        if entry(for: issued, tapped: tapped) == nil {
            if let info = try? await candidate.getPublicSystemInfo(), let name = info.serverName {
                serverName = name
            }
            try Task.checkCancellation()
        }

        // Looked for again: another sign-in may have added it meanwhile.
        if var existing = entry(for: issued, tapped: tapped) {
            // With a live session this is a genuine duplicate add: the entry
            // keeps the token it has. Otherwise it survived a session-expiry
            // (token dropped, entry kept), so the user is re-authenticating:
            // it takes the new token over.
            let hasLiveSession = isAuthenticated && activeServerId == existing.id && token(for: existing) != nil
            if hasLiveSession { throw SessionError.duplicateServer }
            let replaced = try save(issued, for: existing, replacing: existing)
            if existing.jellyfinID != issued.serverID, let index = servers.firstIndex(where: { $0.id == existing.id }) {
                existing.jellyfinID = issued.serverID
                servers[index] = existing
                saveServers()
            }
            if activeServerId == existing.id { activeTokenRevision += 1 }
            await activate(existing, token: issued.token)
            publishSignIn(to: existing)
            endSession(replaced.issued)
            return
        }

        let config = ServerConfig(
            id: UUID().uuidString,
            name: serverName,
            url: issued.url,
            username: username,
            userId: issued.userId,
            jellyfinID: issued.serverID
        )

        // Persist the token first: if the Keychain rejects it, fail the login
        // visibly rather than leaving a session that vanishes on next launch.
        _ = try save(issued, for: config, replacing: config)

        servers.append(config)
        if defaultServerId == nil {
            defaultServerId = config.id
        }
        saveServers()

        self.logoutReason = nil
        await activate(config, token: issued.token)
        publishSignIn(to: config)
    }

    /// The saved server a sign-in is for. An edit can leave two entries with
    /// one address and user: the one whose "Sign in again" was tapped, then
    /// the active one, then the first.
    private func entry(for issued: IssuedToken, tapped: String?) -> ServerConfig? {
        let same = servers.filter { $0.kind == .jellyfin && $0.url == issued.url && $0.userId == issued.userId }
        return same.first { $0.id == tapped } ?? same.first { $0.id == activeServerId } ?? same.first
    }

    /// Only once the client is on the new server: the authenticated root is
    /// keyed on `activeServerId` and reloads as it changes (apple#422). The
    /// app would also raise a leftover re-auth prompt over it.
    private func publishSignIn(to server: ServerConfig) {
        reauthServer = nil
        activeServerId = server.id
        saveServers()
    }

    /// Begins a temporary server-client scope without changing the selected
    /// server in the app chrome. The returned token must be ended by the route
    /// that began it. Scopes are serialized and retain their parent server so
    /// nested title and person routes restore the exact client they inherited.
    func beginServerScope(for serverID: String) async -> ServerClientScopeToken? {
        // Scopes repoint JellyfinClient.shared, so they stay Jellyfin-only.
        guard let server = servers.first(where: { $0.id == serverID }),
              server.kind == .jellyfin,
              let token = token(for: server) else {
            return nil
        }

        await clientConfigurationMutex.lock()
        let scope = clientScopeStack.begin(
            previousServerID: configuredServerID ?? activeServerId
        )
        // Read again: a sign-in may have replaced it while this waited.
        await configureClient(for: server, token: self.token(for: server) ?? token, mirrorDefaults: false)
        await clientConfigurationMutex.unlock()
        return scope
    }

    /// Ends a temporary server-client scope and restores its parent. If a
    /// parent disappears before a nested route, the stack is re-linked so the
    /// nested route still restores the parent of that removed scope.
    func endServerScope(_ scope: ServerClientScopeToken) async {
        await clientConfigurationMutex.lock()

        guard let removal = clientScopeStack.end(scope) else {
            await clientConfigurationMutex.unlock()
            return
        }

        if !removal.wasTop {
            await clientConfigurationMutex.unlock()
            return
        }

        await configureClient(
            forServerID: removal.entry.previousServerID,
            mirrorDefaults: clientScopeStack.isEmpty
        )
        await clientConfigurationMutex.unlock()
    }

    func switchServer(to id: String) async {
        await noteUserChoseServer()
        guard id != activeServerId, let server = servers.first(where: { $0.id == id }) else { return }
        guard let token = token(for: server) else {
            // Token was dropped by a past session expiry (the entry was kept so
            // the user could re-authenticate). Prompt a prefilled re-auth
            // instead of silently doing nothing when they tap this server.
            reauthServer = server
            return
        }
        // Point the client at the new server first: the authenticated root is
        // keyed on activeServerId, so publishing it earlier rebuilt Home against
        // the old server with nothing to reload it afterwards (apple#422).
        guard server.kind == .plex else {
            // A Plex re-pick still running belongs to a server that is no
            // longer active: stop its plex.tv lookup and probes.
            plexLaunchResolveTask?.cancel()
            await activate(server, token: token)
            activeServerId = id
            saveServers()
            return
        }
        // A Plex server is handed over the way launch restores one: its last
        // good address now, plex.tv's list and the picker behind it. A switch
        // used to keep the saved address forever (task 20b).
        await activate(plexServerAtLastGoodAddress(server), token: token)
        activeServerId = id
        saveServers()
        startPlexLaunchReresolve(serverID: id)
    }

    @discardableResult
    func setDefaultServer(to id: String) -> Bool {
        guard servers.contains(where: { $0.id == id }), defaultServerId != id else { return false }

        let previousDefaultID = defaultServerId
        defaultServerId = id
        guard saveServers() else {
            defaultServerId = previousDefaultID
            return false
        }
        return true
    }

    /// The active Jellyfin server's address and user under the pre
    /// multi-server keys, which unscoped routes and the image pipeline still
    /// read. Never its token (#1063).
    private func mirrorServerDefaults(_ server: ServerConfig) {
        UserDefaults.standard.set(server.url.absoluteString, forKey: "serverURL")
        UserDefaults.standard.set(server.userId, forKey: "userId")
        UserDefaults.standard.set(server.username, forKey: "userName")
        // The image pipeline picks the mirror's credential from these keys.
        SashimiImagePipeline.credentialsChanged()
    }

    private func configureClient(for server: ServerConfig, token: String, mirrorDefaults: Bool) async {
        // The shared Jellyfin client never points at a Plex server: a scope
        // ending back on an active Plex server leaves it unconfigured.
        guard server.kind == .jellyfin else {
            await JellyfinClient.shared.clearCredentials()
            configuredServerID = nil
            return
        }
        if mirrorDefaults {
            mirrorServerDefaults(server)
        }
        await JellyfinClient.shared.configure(
            serverURL: server.url, accessToken: token, userId: server.userId, deviceId: server.sentDeviceId)
        configuredServerID = server.id
    }

    private func configureClient(forServerID serverID: String?, mirrorDefaults: Bool = true) async {
        guard let serverID,
              let server = servers.first(where: { $0.id == serverID }),
              let token = token(for: server) else {
            await JellyfinClient.shared.clearCredentials()
            configuredServerID = nil
            return
        }
        await configureClient(for: server, token: token, mirrorDefaults: mirrorDefaults)
    }

    /// Remove a saved server. Removing the active one activates the next;
    /// removing the last returns to the signed-out state.
    func removeServer(id: String) async {
        guard let idx = servers.firstIndex(where: { $0.id == id }) else { return }
        let removedDefault = defaultServerId == id
        revokeServerSession(id)
        ServerToken.delete(serverID: id)
        ServerDeviceID.forget(id)
        let removed = servers.remove(at: idx)
        forgetPlexServerState(id)
        forgetLocalTraces(of: removed)
        _ = ensureDefaultServer(preferFirstSavedServer: removedDefault)

        if activeServerId == id {
            // The first remaining server that can still sign in: one whose
            // session expired (kept on purpose for re-auth) must not turn
            // "remove this server" into a sign-out while others are usable.
            if let (next, token) = servers.lazy
                .compactMap({ server in self.token(for: server).map { (server, $0) } })
                .first {
                // Client first, then the id the authenticated root is keyed
                // on (as in switchServer, apple#422).
                // Persist the removal before the suspension: an app that dies
                // mid-hand-over must not bring the removed server back.
                // Launch restores from defaultServerId, already corrected.
                saveServers()
                if next.kind == .plex {
                    // Same hand-over as restore: the last good address now,
                    // the connection picker behind it.
                    await activate(plexServerAtLastGoodAddress(next), token: token)
                    startPlexLaunchReresolve(serverID: next.id)
                } else {
                    await activate(next, token: token)
                }
                activeServerId = next.id
                saveServers()
            } else {
                activeServerId = nil
                saveServers()
                await dropPlexClient()
                await clientConfigurationMutex.lock()
                await JellyfinClient.shared.clearCredentials()
                configuredServerID = nil
                await clientConfigurationMutex.unlock()
                forgetSessionStores()
                self.serverURL = nil
                self.currentUser = nil
                clearAdministratorFlag()
                self.logoutReason = .userInitiated
                self.isAuthenticated = false
            }
        } else {
            saveServers()
        }
    }

    /// Sign out of the ACTIVE server (removes it from the list). A session
    /// expiry keeps the entry so the user can re-authenticate; it just
    /// drops to signed-out state.
    /// Signs out of the active server.
    ///
    /// Flips the published state synchronously so the UI switches to the login
    /// screen immediately, then does the teardown in ONE ordered task.
    ///
    /// This used to fire two independent tasks -- `removeServer(id:)` and
    /// `clearCredentials()`. Both inherit @MainActor, so removeServer ran first
    /// and, with a second saved server, called `activate(next:)`, which suspends
    /// at `await JellyfinClient.shared.configure(...)`. clearCredentials then
    /// landed in that suspension window and nulled the client the activate had
    /// just configured, before activate resumed and set isAuthenticated = true.
    /// The result was an app that looked signed in but threw notConfigured on
    /// every request until it was force-quit. Sign-out also silently became
    /// "switch to my other server", which is not what the button says.
    ///
    /// `refused`: the token the server refused; without it, the one saved now.
    func logout(reason: LogoutReason = .userInitiated, refused: String? = nil) {
        forgetSessionStores()
        plexLaunchResolveTask?.cancel()
        let plexClient = activePlexClient
        activePlexClient = nil
        Task { await plexClient?.setOnFailure(nil) }
        self.serverURL = nil
        self.currentUser = nil
        clearAdministratorFlag()
        self.logoutReason = reason
        self.reauthServer = nil
        self.isAuthenticated = false
        guard reason == .sessionExpired else {
            pendingTeardown = Task { await teardownSession() }
            return
        }
        // Taken now: a new sign-in may save another token, or be to another
        // server, before the teardown runs.
        let expired = activeServer
        let expiredToken = refused ?? expired.flatMap { token(for: $0) }
        pendingTeardown = Task { await teardownExpiredSession(on: expired, refused: expiredToken) }
    }

    /// Ends a Jellyfin server's session on the server before its token is
    /// forgotten here, so "Sign Out" or "Remove" really ends it: the token
    /// stops working and the device leaves the server's Devices list. Runs on
    /// its own (best effort, short timeout); nothing waits on it. A Plex token
    /// is the person's plex.tv account token, shared with their other servers,
    /// so it is not revoked.
    ///
    /// The server's scoped client leaves the cache here and is closed once
    /// the revocation has been sent, so nothing of it outlives the server.
    ///
    /// Not a token another saved server has too: that one stays signed in.
    private func revokeServerSession(_ serverID: String) {
        offlinePositions?.willRemoveServer(serverID)
        let token = servers.first { $0.id == serverID }.flatMap { self.token(for: $0) }
        guard let token, !isHeld(token, besides: serverID), let client = makeClient(for: serverID) else {
            ScopedJellyfinClients.remove(serverID: serverID)
            return
        }
        ScopedJellyfinClients.take(serverID: serverID)
        lastSessionRevocation = Task {
            await client.revokeSession()
            await client.close()
        }
    }

    /// A server that is gone from the list leaves nothing behind on the
    /// device: its certificate exceptions and pin (unless another saved
    /// server uses the same host) and the cached artwork. The image cache
    /// holds every server's pictures under their URLs, so it is cleared
    /// whole; the remaining servers' artwork simply loads again.
    private func forgetLocalTraces(of removed: ServerConfig) {
        if let host = removed.url.host?.lowercased(),
           !servers.contains(where: { $0.url.host?.lowercased() == host }) {
            CertificateTrustSettings.shared.forgetHost(host)
        }
        SashimiImagePipeline.removeAllCachedImages()
        // Queued playback reports for a server that is gone could never be
        // delivered; they only sat in the queue for 30 days (#999).
        PlaybackReportStore.shared.removeReports(forServer: removed.id)
    }

    /// Signed out: nothing of the last account's Watchlist or Wrapped stays on screen or in memory.
    private func forgetSessionStores() {
        WatchlistStore.shared.reset()
        WrappedStore.shared.reset()
        watchlistSessionServerID = nil
    }

    /// Keeps the entry so the user can sign in to it again, and its queued
    /// playback reports, which go out after that. Only what belongs to the
    /// refused token goes: a sign-in may finish meanwhile, to this server or
    /// another one (#1171).
    private func teardownExpiredSession(on expired: ServerConfig?, refused: String?) async {
        migrateLegacyTokenSlot()
        if let expired {
            if newerToken(of: expired, than: refused) == nil { ServerToken.delete(serverID: expired.id) }
            ScopedJellyfinClients.remove(serverID: expired.id)
        }
        // As when signing out.
        KeychainHelper.delete(forKey: keychainAccessTokenKey)
        await clientConfigurationMutex.lock()
        // Two entries of one account can have the same token: the other one's
        // own 401 sees to that.
        if configuredServerID == nil || configuredServerID == expired?.id,
           await JellyfinClient.shared.clearCredentials(ifOn: refused) { configuredServerID = nil }
        await clientConfigurationMutex.unlock()

        // Straight back in with the newer token, unless a sign-in or a switch
        // is seeing to it, or the user has signed out.
        guard let expired, let server = servers.first(where: { $0.id == expired.id }),
              let newer = newerToken(of: server, than: refused),
              !isAuthenticated, activationsUnderWay == 0,
              activeServerId == server.id, logoutReason == .sessionExpired else { return }
        activeTokenRevision += 1
        reauthServer = nil
        await activateSaved(server, token: newer)
        logoutReason = nil
    }

    private func newerToken(of server: ServerConfig, than refused: String?) -> String? {
        token(for: server).flatMap { $0 == refused ? nil : $0 }
    }

    /// The user signed out.
    private func teardownSession() async {
        // A legacy slot left by a launch whose Keychain was locked reaches its
        // owner server first, while that server is still in the list; the
        // slot itself is deleted below.
        migrateLegacyTokenSlot()
        if let active = activeServerId {
            // Drop the entry WITHOUT removeServer's successor-activation.
            // That behaviour is right for "remove this server" in Settings,
            // but signing out should sign out, not hop to another account.
            if let idx = servers.firstIndex(where: { $0.id == active }) {
                revokeServerSession(active)
                ServerToken.delete(serverID: active)
                ServerDeviceID.forget(active)
                let removed = servers.remove(at: idx)
                forgetPlexServerState(active)
                forgetLocalTraces(of: removed)
            }
            _ = ensureDefaultServer()
            activeServerId = nil
            saveServers()
        }
        // Nothing writes the legacy slot any more, but one an old build left
        // behind (its migration waiting on a locked Keychain) plus the
        // serverURL/userId mirror would let the pre multi-server migration
        // sign a signed-out user back in at the next launch.
        KeychainHelper.delete(forKey: keychainAccessTokenKey)
        await clientConfigurationMutex.lock()
        await JellyfinClient.shared.clearCredentials()
        configuredServerID = nil
        await clientConfigurationMutex.unlock()
    }
}

extension SessionManager {
    private var editAuthenticator: ServerEditCoordinator.Authenticator {
        { url, username, password in
            let client = JellyfinClient()
            // A one-off client: its sessions go when the check is done.
            defer { Task { await client.close() } }
            let (result, deviceId) = try await Self.passwordSignIn(on: client, at: url, username: username, password: password)
            let serverName = try? await client.getPublicSystemInfo().serverName
            return ServerEditAuthentication(
                accessToken: result.accessToken,
                deviceId: deviceId,
                username: result.user.name,
                userId: result.user.id,
                serverName: serverName,
                serverID: result.serverId
            )
        }
    }

    /// The token, its id and the entry, or none of them. Returns what the new
    /// token replaced.
    private func saveEdit(_ prepared: PreparedServerEdit, issued: IssuedToken?, at index: Int) throws -> ReplacedCredential? {
        let current = servers[index]
        // First: if the app is killed before the rest is saved, what is unsent
        // already carries the name of the user it belongs to.
        keepUnsentReports(of: current, nowSignedInAs: prepared.server.userId)
        let replaced = try issued.map { try save($0, for: prepared.server, replacing: current) }

        servers[index] = prepared.server
        guard saveServers() else {
            // Roll back all of the record if metadata cannot be
            // persisted after a successful credential write.
            servers[index] = current
            if let replaced, !replaced.putBack() {
                logger.error("Could not restore the previous credential after server edit rollback")
            }
            throw SessionError.credentialStorageFailed
        }
        return replaced
    }

    /// Edits a saved server without disturbing the active shared client until
    /// any changed connection credentials have been verified. Alias-only
    /// changes remain local and do not contact Jellyfin.
    func updateServer(
        id: String,
        nameOverride: String?,
        serverURL: URL,
        username: String,
        password: String?,
        authenticate: ServerEditCoordinator.Authenticator? = nil
    ) async throws {
        guard let current = servers.first(where: { $0.id == id }) else {
            throw SessionError.serverNotFound
        }
        // The edit flow signs in to Jellyfin; a Plex server's address and
        // account come from plex.tv.
        guard current.kind == .jellyfin else { throw SessionError.serverNotEditable }

        let request = ServerEditRequest(
            nameOverride: nameOverride,
            serverURL: serverURL,
            username: username,
            password: password
        )
        let connectionChanged = request.changesConnection(from: current)
        guard !connectionChanged || keychainAnswers() else { throw SessionError.credentialStorageFailed }
        if connectionChanged { serversBeingEdited.append(id) }
        defer {
            if connectionChanged, let index = serversBeingEdited.firstIndex(of: id) { serversBeingEdited.remove(at: index) }
        }
        // Made now: another window may change the entry's user meanwhile.
        let client = makeClient(for: id)
        // Before the old session is ended.
        let newName = request.username != current.username && request.password != nil
        if newName { await sendUnsentReports(of: current, using: client) }

        let prepared = try await ServerEditCoordinator.prepare(
            current: current,
            request: request,
            authenticate: authenticate ?? editAuthenticator
        )
        if !newName, prepared.server.userId != current.userId {
            await sendUnsentReports(of: current, using: client)
        }

        var issued: IssuedToken?
        if let token = prepared.accessToken, let deviceId = prepared.deviceId {
            issued = IssuedToken(token: token, deviceId: deviceId, url: prepared.server.url, userId: prepared.server.userId)
        }
        let previousUserID: String, replaced: ReplacedCredential?
        do {
            try Task.checkCancellation()
            // The list may have changed while the server answered.
            guard let index = servers.firstIndex(where: { $0.id == id }) else { throw SessionError.serverNotFound }
            previousUserID = servers[index].userId
            replaced = try saveEdit(prepared, issued: issued, at: index)
        } catch {
            await giveUp(issued)
            throw error
        }
        // Last, whichever way this ends.
        defer { endSession(replaced?.issued) }

        if prepared.server.userId != previousUserID { sendReportsKept(for: prepared.server) }
        guard activeServerId == id else {
            // A title page may be open on it.
            if connectionChanged { await refreshLiveToken(of: prepared.server) }
            return
        }

        // Alias-only edits are local presentation changes. Do not reactivate
        // the shared client or start another bandwidth probe for them.
        guard connectionChanged else { return }

        if let token = token(for: prepared.server) {
            reauthServer = nil
            await activate(prepared.server, token: token)
            markActiveConnectionChanged()
        } else {
            reauthServer = prepared.server
        }
    }
}

// MARK: - Plex servers

extension SessionManager {
    /// `JellyfinClient.shared` itself whenever the active server is Jellyfin
    /// (or nobody is signed in); the active server's `PlexClient` only while a
    /// Plex server is active. Identity, not a copy.
    var currentClient: any MediaServerClient {
        activePlexClient ?? JellyfinClient.shared
    }

    /// `currentClient.capabilities`; `.jellyfin` when signed out.
    var activeCapabilities: ServerCapabilities {
        currentClient.capabilities
    }

    /// The client a screen showing `serverID`'s items calls. The active server
    /// (or none named): `currentClient`. Another saved server: that server's own
    /// client (`makeMediaClient`), never the active one, with or without a
    /// client scope. Only a server that is no longer saved falls back to
    /// `JellyfinClient.shared`, which a client scope points at it.
    func screenClient(forServerID serverID: String?) -> any MediaServerClient {
        guard let serverID, serverID != activeServerId else { return currentClient }
        return makeMediaClient(for: serverID) ?? JellyfinClient.shared
    }

    /// What a screen showing `serverID`'s items may offer: the active
    /// server's capabilities for nil or the active server, otherwise those of
    /// that saved server's kind.
    /// Refresh Metadata / Delete on a title page for `serverID` (nil: the
    /// active server). See `ItemServerActions`.
    func itemServerActions(for item: BaseItemDto, serverID: String?) -> ItemServerActions {
        ItemServerActions.resolve(
            for: item,
            capabilities: capabilities(forServerID: serverID),
            isAdministrator: isAdministrator,
            onActiveServer: serverID == nil || serverID == activeServerId
        )
    }

    func capabilities(forServerID serverID: String?) -> ServerCapabilities {
        guard let serverID, serverID != activeServerId,
              let server = servers.first(where: { $0.id == serverID }) else { return activeCapabilities }
        return server.kind == .plex ? .plex : .jellyfin
    }

    /// A client permanently tied to one saved server: `makeClient(for:)` for
    /// Jellyfin; for Plex the active server's own client when it is the one
    /// asked for (one timeline throttle per server), otherwise a new one.
    func makeMediaClient(for serverID: String) -> (any MediaServerClient)? {
        guard let server = servers.first(where: { $0.id == serverID }) else { return nil }
        switch server.kind {
        case .jellyfin:
            return makeClient(for: serverID)
        case .plex:
            if let activePlexClient, activePlexClient.serverID == serverID { return activePlexClient }
            guard let token = token(for: server) else { return nil }
            return plexClientFactory(server, token)
        }
    }

    nonisolated static func makePlexClient(config: ServerConfig, token: String) -> PlexClient {
        PlexClient(
            serverID: config.id,
            baseURL: config.url,
            token: token,
            accountUUID: config.plex?.accountUUID ?? config.userId,
            machineIdentifier: config.plex?.machineIdentifier ?? ""
        )
    }

    func dismissPlexServerUnavailable() {
        plexServerUnavailable = nil
    }

    /// Adds the chosen Plex servers, each at the first of its connections to
    /// answer, with its own token under `accessToken.<id>`, then activates the
    /// first one added. Already-saved servers are skipped; servers with no
    /// answering connection are not added. Returns how many were added, and
    /// throws `duplicateServer` when every choice was already saved. Nothing is
    /// saved when the task is cancelled or the Keychain refuses a token.
    func addPlexServers(_ choices: [PlexServerChoice], account: PlexAccount) async throws -> Int {
        await noteUserChoseServer()
        let found = await plexCandidates(choices, account: account)
        let (pending, duplicates, unreachable) = (found.pending, found.duplicates, found.unreachable)
        try Task.checkCancellation()

        guard let first = pending.first else {
            if duplicates > 0 && unreachable == 0 { throw SessionError.duplicateServer }
            if unreachable > 0 { logger.error("No connection answered for \(unreachable) Plex server(s)") }
            return 0
        }

        var savedIDs: [String] = []
        for entry in pending {
            guard saveCredential(entry.token, entry.config) else {
                for id in savedIDs { ServerToken.delete(serverID: id) }
                logger.error("Keychain save for a Plex server token failed")
                throw SessionError.credentialStorageFailed
            }
            savedIDs.append(entry.config.id)
        }

        _ = ensureDefaultServer()
        servers.append(contentsOf: pending.map(\.config))
        if defaultServerId == nil {
            defaultServerId = first.config.id
        }
        // Durable before the activation suspends: the tokens are saved.
        saveServers()
        logoutReason = nil
        // Point the client at it first: the authenticated root is keyed on
        // activeServerId (as in switchServer, apple#422).
        await activate(first.config, token: first.token)
        activeServerId = first.config.id
        saveServers()
        return pending.count
    }

    /// Sign in with Plex finished for a saved Plex server that needed it
    /// (`reauthServer`): saves its fresh token from `choices` (the account's
    /// servers, from plex.tv) and makes it the active server. False, changing
    /// nothing, when the server is no longer saved (removed while sign-in
    /// ran), the account no longer lists it, or the Keychain refuses.
    /// Nothing suspends between the lookup below and the token save, so it
    /// holds until then.
    func reauthorizePlexServer(id: String, from choices: [PlexServerChoice]) async -> Bool {
        await noteUserChoseServer()
        guard let index = servers.firstIndex(where: { $0.id == id }), servers[index].kind == .plex,
              let match = choices.first(where: { $0.id == servers[index].plex?.machineIdentifier }) else { return false }
        guard saveCredential(match.accessToken, servers[index]) else {
            logger.error("Keychain save for a re-authorized Plex server token failed")
            return false
        }
        if !match.connections.isEmpty {
            servers[index].plex?.connections = match.connections
        }
        if plexServerUnavailable?.id == id { plexServerUnavailable = nil }
        logoutReason = nil
        await activate(plexServerAtLastGoodAddress(servers[index]), token: match.accessToken)
        activeServerId = id
        saveServers()
        // Only now: cleared earlier, the signed-out root would show the
        // choice screen for a moment before the app.
        if reauthServer?.id == id { reauthServer = nil }
        // As at launch: the saved address first, a better answer repoints it.
        startPlexLaunchReresolve(serverID: id)
        return true
    }

    /// Sign in with Plex for a saved server found plex.tv no longer lists it
    /// for this account: the "no longer shared" question (Remove / Not now)
    /// replaces the sign-in.
    func reportPlexServerNoLongerShared(_ server: ServerConfig) {
        guard servers.contains(where: { $0.id == server.id }) else { return }
        if reauthServer?.id == server.id { reauthServer = nil }
        plexServerUnavailable = server
    }

    private typealias PlexCandidate = (config: ServerConfig, token: String)

    private struct PlexCandidates {
        var pending: [PlexCandidate] = []
        var duplicates = 0
        var unreachable = 0
    }

    /// Each new choice at its first answering connection, plus how many were
    /// already saved and how many had no connection answer.
    private func plexCandidates(
        _ choices: [PlexServerChoice], account: PlexAccount
    ) async -> PlexCandidates {
        var found = PlexCandidates()
        for choice in choices {
            guard let firstURI = choice.connections.first?.uri else {
                found.unreachable += 1
                continue
            }
            var candidate = ServerConfig(
                id: UUID().uuidString,
                name: choice.name,
                url: firstURI,
                username: account.username,
                userId: account.uuid,
                kind: .plex,
                plex: PlexServerInfo(
                    machineIdentifier: choice.id,
                    accountUUID: account.uuid,
                    isOwned: choice.isOwned,
                    sourceTitle: choice.sourceTitle,
                    connections: choice.connections,
                    lastGoodURI: nil
                )
            )
            if (servers + found.pending.map(\.config)).contains(where: { $0.isSamePlexServer(candidate) }) {
                found.duplicates += 1
                continue
            }
            let picker = plexPicker(machineIdentifier: choice.id)
            guard let picked = await picker.pick(choice.connections) else {
                found.unreachable += 1
                continue
            }
            candidate.url = picked.uri
            candidate.plex?.lastGoodURI = picked.uri
            found.pending.append((candidate, choice.accessToken))
        }
        return found
    }

    /// Runs the connection picker again for a saved Plex server. On success
    /// saves the new `url`/`lastGoodURI` and repoints the live client; on
    /// failure changes nothing and returns false.
    func reresolvePlexConnection(serverID: String) async -> Bool {
        guard let server = servers.first(where: { $0.id == serverID }),
              server.kind == .plex,
              let info = server.plex,
              token(for: server) != nil else { return false }
        let picker = plexPicker(machineIdentifier: info.machineIdentifier)
        guard let picked = await picker.pick(info.connections) else {
            logger.info("No Plex connection answered on re-resolve")
            return false
        }
        // The server may have been removed while the probes ran.
        guard let index = servers.firstIndex(where: { $0.id == serverID }) else { return false }
        servers[index].url = picked.uri
        servers[index].plex?.lastGoodURI = picked.uri
        saveServers()
        if activeServerId == serverID {
            serverURL = picked.uri
        }
        if let client = activePlexClient, client.serverID == serverID {
            await client.repoint(baseURL: picked.uri)
            // A new connection is a new link (a phone that left home Wi-Fi
            // now goes over the internet): measure it for Auto.
            await client.startBandwidthMeasurementIfDue()
        }
        return true
    }

    /// Whether the active server answers, for the offline verdict. A Plex
    /// server that stopped answering at its address (a phone that left home
    /// Wi-Fi) gets one try at its other connections before it counts as gone.
    func probeActiveServer() async -> Bool {
        guard let client = activePlexClient else { return await JellyfinClient.shared.probeReachability() }
        let probe = PlexConnectionPicker.identityProbe(
            machineIdentifier: client.machineIdentifier, session: PlexHTTP.session
        )
        if await probe(client.baseURL) {
            lookForLocalPlexConnection(serverID: client.serverID, current: client.baseURL)
            return true
        }
        return await reresolvePlexConnection(serverID: client.serverID)
    }

    /// Home again after using a remote or relay address: that address still
    /// answers, so nothing fails and nothing would move back. The probe runs
    /// on every network change; look for a local address then, at most once a
    /// minute, behind whatever is on screen.
    private func lookForLocalPlexConnection(serverID: String, current: URL) {
        guard let connections = servers.first(where: { $0.id == serverID })?.plex?.connections,
              connections.contains(where: \.isLocal),
              !connections.contains(where: { $0.isLocal && $0.uri == current }) else { return }
        let now = plexNow()
        if let last = plexLocalLookupAt, now.timeIntervalSince(last) < 60 { return }
        plexLocalLookupAt = now
        plexLocalLookup = Task { _ = await reresolvePlexConnection(serverID: serverID) }
    }

    /// What the active Plex client reported. Each failure kind is handled at
    /// most once per server per 30 s, so a burst of failing requests runs one
    /// re-resolve (or one plex.tv lookup), never a storm.
    func handlePlexFailure(_ failure: PlexClientFailure, serverID: String) async {
        guard activeServerId == serverID, let server = activeServer, server.kind == .plex else { return }
        let key = "\(serverID)|\(failure)"
        let now = plexNow()
        if let last = plexFailureHandledAt[key], now.timeIntervalSince(last) < 30 { return }
        plexFailureHandledAt[key] = now

        switch failure {
        case .network:
            // A failure leaves the screens' own unreachable state in charge.
            _ = await reresolvePlexConnection(serverID: serverID)
        case .unauthorized:
            await refreshPlexServerAccess(server)
        }
    }

    /// The server refused its token: ask plex.tv with the account token
    /// whether this account still reaches the server.
    private func refreshPlexServerAccess(_ server: ServerConfig) async {
        // Another account's access says nothing about this entry's, and its
        // token must not end up in it (#1151).
        guard plexAccountStore.token() != nil, Self.isAccount(plexAccountStore.account, of: server) else {
            reauthServer = server
            return
        }
        let choices: [PlexServerChoice]
        do {
            choices = try await plexAccountStore.servers()
        } catch PlexError.unauthorized {
            // The account token itself was revoked: `servers()` has already
            // signed out of Plex on this device, whichever server is active
            // now. Saved Plex servers are kept. The sign-in prompt is for this
            // server only, so not over one the user switched to meanwhile.
            guard activeServerId == server.id else { return }
            reauthServer = server
            return
        } catch PlexError.notSignedIn {
            guard activeServerId == server.id else { return }
            reauthServer = server
            return
        } catch {
            logger.error("Could not refresh Plex server access")
            return
        }
        guard let machineIdentifier = server.plex?.machineIdentifier,
              let match = choices.first(where: { $0.id == machineIdentifier }) else {
            // No prompt over a server the user switched to meanwhile.
            guard activeServerId == server.id else { return }
            plexServerUnavailable = server
            return
        }
        // A server removed while plex.tv answered gets no token: it would be
        // orphaned in the Keychain.
        guard let index = servers.firstIndex(where: { $0.id == server.id }) else { return }
        // The refreshed token is saved even if the user switched away: it is
        // this server's credential for its next activation.
        guard ServerToken.save(match.accessToken, for: servers[index]) else {
            logger.error("Keychain save for a refreshed Plex server token failed")
            return
        }
        if !match.connections.isEmpty {
            servers[index].plex?.connections = match.connections
            saveServers()
        }
        guard activeServerId == server.id else { return }
        // Refresh the live client in place: screens holding it (the player)
        // keep working with the new token, and its failure handler stays.
        if let client = activePlexClient, client.serverID == server.id {
            await client.refresh(token: match.accessToken)
        } else {
            await installPlexClient(for: servers[index], token: match.accessToken)
        }
    }

    /// Plex activation: the shared Jellyfin client loses its credentials (so a
    /// Jellyfin call fails `notConfigured` and never reaches the Plex host),
    /// the legacy mirrors never get the Plex URL or token, and no Jellyfin
    /// probe or admin lookup runs. The Plex client probes its own link.
    private func activatePlex(_ server: ServerConfig, token: String) async {
        await clientConfigurationMutex.lock()
        await JellyfinClient.shared.clearCredentials()
        configuredServerID = nil
        mirrorPlexServerDefaults(server)
        await clientConfigurationMutex.unlock()
        await installPlexClient(for: server, token: token)
        // As on Jellyfin: measure the link in the background so the first
        // Auto play starts from a bandwidth-appropriate cap.
        await activePlexClient?.startBandwidthMeasurement()
        HomeSnapshots.shared.remember(serverID: server.id)
        #if os(tvOS)
        // Plex has no Top Shelf: drop the last Jellyfin account's rows now,
        // not only when Home next loads (it may never, offline).
        HomeViewModel.clearTopShelf()
        #endif

        serverURL = server.url
        currentUser = UserDto(id: server.userId, name: AccountName.shown(server.username), serverID: nil, primaryImageTag: nil)
        isAuthenticated = true
        clearAdministratorFlag()
    }

    /// The new client is ready before it replaces the old one in one step,
    /// so `currentClient` never falls back to the unconfigured shared
    /// Jellyfin client between two Plex servers.
    private func installPlexClient(for server: ServerConfig, token: String) async {
        let client = plexClientFactory(server, token)
        await client.setOnFailure(plexFailureHandler(serverID: server.id))
        let previous = activePlexClient
        activePlexClient = client
        await previous?.setOnFailure(nil)
    }

    /// Forgets the held Plex client; a request of it still in flight can no
    /// longer report failures.
    private func dropPlexClient() async {
        guard let client = activePlexClient else { return }
        activePlexClient = nil
        await client.setOnFailure(nil)
    }

    /// PlexClient awaits this before it throws, so it only starts the work.
    private func plexFailureHandler(serverID: String) -> @Sendable (PlexClientFailure) async -> Void {
        { [weak self] failure in
            Task { @MainActor [weak self] in
                await self?.handlePlexFailure(failure, serverID: serverID)
            }
        }
    }

    /// The legacy single-server keys feed unscoped Jellyfin routes and the
    /// image pipeline's fallback, which sends the active Jellyfin server's
    /// token to the legacy origin. With Plex active they must not hold the
    /// Plex URL.
    private func mirrorPlexServerDefaults(_ server: ServerConfig) {
        UserDefaults.standard.removeObject(forKey: userDefaultsServerURLKey)
        UserDefaults.standard.set(server.userId, forKey: userDefaultsUserIdKey)
        UserDefaults.standard.set(server.username, forKey: "userName")
        // Nothing writes the legacy slot any more, but one an old build left
        // behind must not survive into a Plex session (see teardownSession).
        // It reaches its Jellyfin owner first, if a locked Keychain kept the
        // launch migration from moving it.
        migrateLegacyTokenSlot()
        KeychainHelper.delete(forKey: keychainAccessTokenKey)
        SashimiImagePipeline.credentialsChanged()
    }

    /// Launch: the saved server at its last good address, without waiting
    /// for any probe. An unreachable server would otherwise hold the launch
    /// for the picker's budget plus grace (~10 s).
    private func plexServerAtLastGoodAddress(_ server: ServerConfig) -> ServerConfig {
        var config = servers.first(where: { $0.id == server.id }) ?? server
        if let lastGood = config.plex?.lastGoodURI {
            config.url = lastGood
        }
        return config
    }

    /// Re-runs the picker behind an activation (launch, switch, hand-over);
    /// a better answer repoints the live client. plex.tv's connection list is
    /// read first, so a connection added on the server after sign-in (a LAN
    /// address, say) can win. If nothing answers the last good address stays
    /// and the first failing request re-resolves again.
    private func startPlexLaunchReresolve(serverID: String) {
        plexLaunchResolveTask?.cancel()
        plexLaunchResolveTask = Task { @MainActor [weak self] in
            await self?.refreshPlexConnections(serverID: serverID)
            guard !Task.isCancelled else { return }
            _ = await self?.reresolvePlexConnection(serverID: serverID)
        }
    }

    /// Replaces a saved Plex server's connections with the ones plex.tv lists
    /// now. The list was otherwise only refreshed after a 401 or a new
    /// sign-in. Any plex.tv failure, or a server plex.tv no longer lists,
    /// keeps the saved list.
    ///
    /// A real 401 means plex.tv revoked the account token: `servers()` has
    /// signed out of Plex on this device. That is logged and, if this server
    /// is still active, surfaced with the same sign-in prompt the 401 path
    /// uses, rather than the account row, Watchlist link and Requests sign-in
    /// vanishing with no explanation.
    ///
    /// plex.tv gets `plexTVRefreshDeadline` (5 s): with the internet down and
    /// the LAN up, its request would otherwise hold the pick for the full
    /// 20 s request timeout. No answer in time keeps the saved list.
    private func refreshPlexConnections(serverID: String) async {
        guard plexAccountStore.token() != nil,
              let machineIdentifier = servers.first(where: { $0.id == serverID })?.plex?.machineIdentifier else { return }
        let account = plexAccountStore.account
        let choices: [PlexServerChoice]
        do {
            guard let answered = try await plexTVServers(within: plexTVRefreshDeadline) else {
                logger.info("plex.tv didn't answer the connection refresh in time; keeping the saved list")
                return
            }
            choices = answered
        } catch PlexError.unauthorized {
            logger.info("plex.tv refused the Plex account token during a connection refresh; signed out of Plex")
            if !Task.isCancelled, activeServerId == serverID,
               let server = servers.first(where: { $0.id == serverID }), Self.isAccount(account, of: server) {
                reauthServer = server
            }
            return
        } catch {
            return
        }
        // Cancelled (logout, a switch away) while plex.tv answered: write nothing.
        guard !Task.isCancelled,
              let match = choices.first(where: { $0.id == machineIdentifier }),
              !match.connections.isEmpty,
              let index = servers.firstIndex(where: { $0.id == serverID }),
              // Another account's list isn't this entry's (#1151).
              Self.isAccount(account, of: servers[index]),
              servers[index].plex?.connections != match.connections else { return }
        servers[index].plex?.connections = match.connections
        saveServers()
    }

    /// plex.tv's server list, or nil when it doesn't answer within
    /// `deadline` (the request is then cancelled).
    private func plexTVServers(within deadline: Duration) async throws -> [PlexServerChoice]? {
        let store = plexAccountStore
        return try await withThrowingTaskGroup(of: [PlexServerChoice]?.self) { group in
            group.addTask { @MainActor in try await store.servers() }
            group.addTask {
                try await Task.sleep(for: deadline)
                return nil
            }
            defer { group.cancelAll() }
            return try await group.next().flatMap { $0 }
        }
    }

    private func plexPicker(machineIdentifier: String) -> PlexConnectionPicker {
        if let plexConnectionPicker { return plexConnectionPicker }
        return PlexConnectionPicker(probe: PlexConnectionPicker.identityProbe(
            machineIdentifier: machineIdentifier, session: PlexHTTP.session
        ))
    }

    /// A removed server leaves nothing Plex behind.
    private func forgetPlexServerState(_ serverID: String) {
        PlexLiveAddresses.remove(for: serverID)
        HomeSnapshots.shared.forget(serverID: serverID)
        if plexServerUnavailable?.id == serverID { plexServerUnavailable = nil }
        plexFailureHandledAt = plexFailureHandledAt.filter { !$0.key.hasPrefix("\(serverID)|") }
    }
}
