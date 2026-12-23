import Foundation

/// Sign in with Plex, then choose which of the account's servers to add: the
/// first-run "Sign in with Plex" and Settings › Servers › Add Server › Plex.
/// With the shared Plex account it skips the code; otherwise it shows the
/// plex.tv/link code (Apple TV) or Plex's own sign-in page (iPhone, iPad and
/// Mac) and fills the shared account from the PIN. Never holds or logs a
/// token beyond the PIN poll.
@MainActor
final class PlexServerPickerModel: ObservableObject {
    enum State: Equatable {
        case idle
        case awaitingCode(String)
        /// Plex's sign-in page should be open for this PIN.
        case awaitingWebPage(PlexPin)
        case loadingServers
        case choosing([PlexServerChoice])
        case adding
        case done
        case failed(String)
    }

    /// How the person signs in: a code typed at plex.tv/link, or Plex's page.
    enum SignInStyle { case code, webPage }

    @Published private(set) var state: State = .idle
    /// PIN checks started so far, for `PlexWebSignIn`'s last look.
    private(set) var pinChecks = 0
    /// Machine identifiers of the servers to add; owned and online shared
    /// servers start chosen.
    @Published var selected: Set<String> = []

    private let account: PlexAccountProviding
    private let session: SessionManager
    private let pinClient: PlexPinClient
    private let pollInterval: Duration
    private let pinLifetime: Duration
    private let signIn: SignInStyle
    /// A saved Plex server that needs Plex sign-in again: after sign-in its
    /// token is refreshed and it becomes active, with no list to choose from.
    let reauthServer: ServerConfig?
    /// Its name for the title; with the account when the server is saved for
    /// more than one. Settled up front: adding an entry would change it
    /// while the screen goes away.
    let reauthServerName: String?
    /// The person has just signed in here: Try Again keeps that sign-in, also
    /// when it is another account than `reauthServer`'s.
    private var hasJustSignedIn = false
    /// The last sign-in was no use for `reauthServer`. Plex's page then opens
    /// without the browser's sign-in, which would give the same account again.
    private(set) var needsAnotherAccount = false
    /// That sign-in was for this saved server: offered instead of trying again.
    private(set) var otherSavedServer: ServerConfig?
    private var otherChoice: PlexServerChoice?
    /// Bumped by `cancel()` and each `start()`, so a flow that was waiting on
    /// plex.tv when the person cancelled changes nothing.
    private var epoch = 0
    /// The add under way, so `cancel()` stops it before anything is saved
    /// (`addPlexServers` checks for cancellation after its probes).
    private var addTask: Task<Int, Error>?

    init(account: PlexAccountProviding = PlexAccountStore.shared, session: SessionManager = .shared,
         pinClient: PlexPinClient = .init(clientIdentifier: PlexClientIdentity.identifier(defaults: .standard)),
         pollInterval: Duration = .seconds(2), pinLifetime: Duration = .seconds(900),
         reauthServer: ServerConfig? = nil, signIn: SignInStyle = .code) {
        self.reauthServer = reauthServer
        reauthServerName = reauthServer.map { ServerSwitcherText.name(of: $0, among: session.servers) }
        self.account = account
        self.session = session
        self.pinClient = pinClient
        self.pollInterval = pollInterval
        self.pinLifetime = pinLifetime
        self.signIn = signIn
    }

    /// The account's name, once signed in ("Signed in as …").
    var accountName: String? { account.account.map(\.username).flatMap { $0.isEmpty ? nil : $0 } }

    /// With the shared account: straight to its servers. Otherwise the
    /// plex.tv/link code, polled until it is linked, adopted as the shared
    /// account, then the servers.
    func start() async {
        epoch += 1
        let current = epoch
        selected = []
        otherSavedServer = nil
        // Not for an entry of another account: skipping the sign-in would
        // leave no way back into that one.
        if account.token() != nil,
           hasJustSignedIn || reauthServer.map({ SessionManager.isAccount(account.account, of: $0) }) ?? true {
            await loadServers(epoch: current, codeOnRevoked: true)
            return
        }
        await signInWithCode(epoch: current)
    }

    /// Adds the chosen servers. `.done` once at least one was added; an error
    /// naming the server when none answered.
    func add() async {
        guard case .choosing(let choices) = state, let owner = account.account else { return }
        let chosen = choices.filter { selected.contains($0.id) }
        guard !chosen.isEmpty else { return }
        await add(chosen, epoch: epoch) { [session] in try await session.addPlexServers(chosen, account: owner) }
    }

    private func add(_ chosen: [PlexServerChoice], epoch current: Int,
                     with adding: @escaping @MainActor () async throws -> Int) async {
        state = .adding
        let task = Task { try await adding() }
        addTask = task
        defer { if current == epoch { addTask = nil } }
        do {
            let added = try await task.value
            guard current == epoch else { return }
            state = added > 0 ? .done : .failed(PlexPickerText.couldntReach(chosen))
        } catch is CancellationError {
            return
        } catch {
            guard current == epoch else { return }
            state = .failed(error.localizedDescription)
        }
    }

    func cancel() {
        epoch += 1
        addTask?.cancel()
        addTask = nil
        hasJustSignedIn = false
        state = .idle
        selected = []
    }

    func toggle(_ choice: PlexServerChoice) {
        if selected.contains(choice.id) {
            selected.remove(choice.id)
        } else {
            selected.insert(choice.id)
        }
    }

    // MARK: Plex's page

    var isAwaitingWebPage: Bool {
        if case .awaitingWebPage = state { return true }
        return false
    }

    func webSignInURL(for pin: PlexPin) -> URL {
        PlexPinClient.webSignInURL(clientIdentifier: pinClient.clientIdentifier, code: pin.code)
    }

    /// Returns once the page has done its job: signed in, expired or cancelled.
    func webPageFinished() async {
        for await value in $state.values {
            if case .awaitingWebPage = value { continue }
            return
        }
    }

    /// The primary button: "Add", or "Add N servers" when more than one is chosen.
    var addTitle: String { PlexPickerText.addTitle(count: selected.count) }

    /// Owned servers, and shared servers that are online (#958): a shared
    /// server was easy to skip when only owned ones started ticked.
    static func initialSelection(for choices: [PlexServerChoice]) -> Set<String> {
        Set(choices.filter { $0.isOwned || $0.presence }.map(\.id))
    }

    static func label(for choice: PlexServerChoice) -> String {
        guard !choice.isOwned, let owner = choice.sourceTitle, !owner.isEmpty else { return choice.name }
        return String(localized: "\(choice.name) · Shared by \(AccountName.shown(owner))")
    }

    // MARK: Flow

    private func signInWithCode(epoch current: Int) async {
        let pin: PlexPin
        do {
            pin = try await pinClient.createPin(strong: signIn == .webPage)
        } catch {
            if current == epoch { state = .failed(PlexPickerText.couldntReachPlex) }
            return
        }
        guard current == epoch else { return }
        let waiting: State = signIn == .webPage ? .awaitingWebPage(pin) : .awaitingCode(pin.code)
        state = waiting
        let token = await pinClient.waitForToken(
            pinId: pin.id,
            deadline: .now + pinLifetime,
            interval: pollInterval,
            isWaiting: { self.epoch == current && self.state == waiting },
            onCheck: { self.pinChecks += 1 }
        )
        guard current == epoch, state == waiting else { return }
        guard let token else {
            if !Task.isCancelled { state = .failed(signIn == .webPage ? PlexPickerText.signInExpired : PlexPickerText.codeExpired) }
            return
        }
        state = .loadingServers
        // Cancelled while plex.tv checks the token: the account there was stays.
        let check = await account.adopt(token: token, isWanted: { self.epoch == current })
        guard current == epoch else { return }
        switch check {
        case .cancelled:
            return
        case .signedIn:
            hasJustSignedIn = true
            await loadServers(epoch: current, codeOnRevoked: false)
        case .rejected:
            state = .failed(PlexPickerText.rejected)
        case .unreachable:
            state = .failed(PlexPickerText.couldntReachPlex)
        case .notSaved:
            state = .failed(PlexPickerText.notSaved)
        }
    }

    /// The account's servers, less those already saved (signed out with all
    /// of them saved, it signs back in to one). A revoked shared token
    /// (signed out by `servers()`) falls back to the code, once.
    private func loadServers(epoch current: Int, codeOnRevoked: Bool) async {
        state = .loadingServers
        let choices: [PlexServerChoice]
        do {
            choices = try await account.servers()
        } catch PlexError.unauthorized where codeOnRevoked {
            guard current == epoch else { return }
            await signInWithCode(epoch: current)
            return
        } catch is CancellationError {
            return
        } catch {
            if current == epoch { state = .failed(PlexPickerText.couldntReachPlex) }
            return
        }
        guard current == epoch else { return }
        if let reauthServer {
            await reauthorize(reauthServer, from: choices, epoch: current)
            return
        }
        guard !choices.isEmpty else {
            state = .failed(PlexPickerText.noServers)
            return
        }
        let accountUUID = account.account?.uuid
        let new = PlexServerChoice.unsaved(choices, saved: session.servers, accountUUID: accountUUID)
        guard !new.isEmpty else {
            // Signed out with every server already saved (its token lost, its
            // own sign-in cancelled): sign back in to one of them rather than
            // a dead end. The default server if it is one, else the first.
            if !session.isAuthenticated, let saved = savedServerToSignBackIn(for: choices, accountUUID: accountUUID) {
                await reauthorize(saved, from: choices, epoch: current)
                return
            }
            state = .failed(PlexPickerText.allAdded)
            return
        }
        selected = Self.initialSelection(for: new)
        state = .choosing(new)
    }

    private func savedServerToSignBackIn(for choices: [PlexServerChoice], accountUUID: String?) -> ServerConfig? {
        let ids = Set(choices.map(\.id))
        let saved = session.servers.filter { server in
            server.kind == .plex && server.plex?.accountUUID == accountUUID
                && ids.contains(server.plex?.machineIdentifier ?? "")
        }
        return saved.first(where: { $0.id == session.defaultServer?.id }) ?? saved.first
    }

    /// Signed in again for `server`, but with another account.
    private func signIn(as other: PlexAccount, insteadOf server: ServerConfig, from choices: [PlexServerChoice],
                        epoch current: Int) async {
        guard let choice = choices.first(where: { $0.id == server.plex?.machineIdentifier }) else {
            askForAnotherAccount(PlexPickerText.accountHasNoAccess(server.displayName))
            return
        }
        // Nothing to add: often the browser's own sign-in, which nobody chose.
        if let saved = session.savedPlexServer(sameAs: server, of: other) {
            otherSavedServer = saved
            otherChoice = choice
            let name = ServerSwitcherText.name(of: server, among: session.servers)
            askForAnotherAccount(PlexPickerText.otherAccountUsed(other.username, name))
            return
        }
        await add([choice], epoch: current) { [session] in
            try await session.addPlexServer(choice, of: other, insteadOf: server) ? 1 : 0
        }
    }

    /// Goes on with the server the sign-in was for; `reauthServer` stays signed out.
    func useOtherSavedServer() async {
        guard case .failed = state, let saved = otherSavedServer, let choice = otherChoice else { return }
        let current = epoch
        state = .adding
        let refreshed = await session.reauthorizePlexServer(id: saved.id, from: [choice])
        if refreshed, session.reauthServer?.id == reauthServer?.id { session.reauthServer = nil }
        guard current == epoch else { return }
        state = refreshed ? .done : .failed(PlexPickerText.notSaved)
    }

    private func askForAnotherAccount(_ message: String) {
        hasJustSignedIn = false
        needsAnotherAccount = true
        state = .failed(message)
    }

    private func reauthorize(_ server: ServerConfig, from choices: [PlexServerChoice], epoch current: Int) async {
        if let other = account.account, !SessionManager.isAccount(other, of: server) {
            await signIn(as: other, insteadOf: server, from: choices, epoch: current)
            return
        }
        guard choices.contains(where: { $0.id == server.plex?.machineIdentifier }) else {
            // Signing in again can't bring it back: ask Remove / Not now.
            session.reportPlexServerNoLongerShared(server)
            state = .done
            return
        }
        state = .adding
        let refreshed = await session.reauthorizePlexServer(id: server.id, from: choices)
        guard current == epoch else { return }
        state = refreshed ? .done : .failed(PlexPickerText.notSaved)
    }
}

/// Copy for Sign in with Plex and the server picker.
enum PlexPickerText {
    static let signInWithJellyfin = String(localized: "Sign in with Jellyfin")
    static let signInWithPlex = String(localized: "Sign in with Plex")
    static let title = String(localized: "Choose your Plex servers")
    static let noServers = String(localized: "This Plex account has no servers you can use.")
    static let allAdded = String(localized: "Every server on this Plex account is already added.")
    static let couldntReachPlex = String(localized: "Couldn't reach Plex. Check your connection and try again.")
    static let codeExpired = String(localized: "That code expired. Try again for a new one.")
    static let signInExpired = String(localized: "That sign-in took too long. Try again.")
    static let rejected = String(localized: "Plex didn't accept that sign-in. Try again.")
    static let notSaved = String(localized: "Sashimi couldn't save your Plex sign-in. Try again.")
    static let yourServer = String(localized: "Your server")
    static let shared = String(localized: "Shared")

    static func addTitle(count: Int) -> String { count > 1 ? String(localized: "Add \(count) servers") : String(localized: "Add") }

    static func couldntReach(_ choices: [PlexServerChoice]) -> String {
        if choices.count == 1, let only = choices.first {
            return String(localized: "Couldn't reach \(only.name). Check that it's on and try again.")
        }
        return String(localized: "Couldn't reach those Plex servers. Check that they're on and try again.")
    }

    static func accountHasNoAccess(_ name: String) -> String { String(localized: "This Plex account doesn't have access to “\(name)”.") }

    static func otherAccountUsed(_ account: String, _ server: String) -> String {
        let account = AccountName.shown(account)
        guard !account.isEmpty else {
            return String(localized: "You signed in to Plex, but “\(server)” uses another account.")
        }
        return String(localized: "You signed in to Plex as \(account), but “\(server)” uses another account.")
    }

    static func use(_ server: ServerConfig) -> String {
        String(localized: "Use \(ServerSwitcherText.label(for: server))")
    }

    static func addedSeparately(_ name: String) -> String {
        String(localized: "“\(name)” was added as a separate server because this is a different Plex account.")
    }
}
