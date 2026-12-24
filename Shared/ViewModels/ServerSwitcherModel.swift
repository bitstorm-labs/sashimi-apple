import Foundation

/// Copy for Switch Server: the tvOS dialog, the iPhone/iPad account menu and
/// the mobile Settings › Servers list (#958).
enum ServerSwitcherText {
    /// The heading over the Plex account's servers that aren't saved yet:
    /// shared ones and the account's own, so it stays neutral.
    static let morePlexServers = String(localized: "More Plex servers")

    /// "Server · account" for a saved server: the Jellyfin username, or the
    /// Plex account's username saved with a Plex server.
    static func label(for server: ServerConfig) -> String {
        named(server.displayName, server.username)
    }

    /// The server's name; "Server · account" when the same server is saved for
    /// another account too.
    static func name(of server: ServerConfig, among saved: [ServerConfig]) -> String {
        saved.contains { $0.id != server.id && $0.isSameServer(as: server) } ? label(for: server) : server.displayName
    }

    /// The saved servers as a menu lists them. The address is there only on
    /// entries that would otherwise read the same (#1177).
    static func entries(for servers: [ServerConfig]) -> [ServerSwitcherEntry] {
        let alike = Dictionary(grouping: servers) { label(for: $0) }
        return servers.map { server in
            let title = label(for: server)
            let group = alike[title, default: []].map(\.displayAddress)
            guard group.count > 1 else { return ServerSwitcherEntry(server: server, title: title, address: nil, shownAddress: nil) }
            let address = shortest(server.displayAddress, among: group, by: withoutScheme)
            let others = group.map { shortest($0, among: group, by: withoutScheme) }
            return ServerSwitcherEntry(
                server: server, title: title, address: address,
                shownAddress: shortest(address, among: others, by: cutInTheMiddle)
            )
        }
    }

    /// `text` made shorter, unless another in the group then reads the same.
    private static func shortest(_ text: String, among group: [String], by shorten: (String) -> String) -> String {
        let short = shorten(text)
        return group.filter { shorten($0) == short }.count > 1 ? text : short
    }

    private static func withoutScheme(_ address: String) -> String {
        var address = address
        for scheme in ["https://", "http://"] where address.lowercased().hasPrefix(scheme) {
            address.removeFirst(scheme.count)
            break
        }
        if address.hasSuffix("/") { address.removeLast() }
        return address
    }

    /// The start and the end are what tell two addresses apart.
    private static func cutInTheMiddle(_ address: String) -> String {
        let limit = 28
        guard address.count > limit else { return address }
        return address.prefix(limit / 2) + "…" + address.suffix(limit / 2 - 1)
    }

    /// "Server · sharer" for a Plex server the account reaches but hasn't
    /// saved; "Server · Your server" when the account owns it; "(offline)"
    /// while plex.tv says it is.
    static func label(for choice: PlexServerChoice) -> String {
        let who = choice.isOwned ? PlexPickerText.yourServer : (choice.sourceTitle ?? "")
        let base = named(choice.name, who)
        return choice.presence ? base : String(localized: "\(base) (offline)")
    }

    /// The line under a saved server in the mobile server list: its address
    /// for Jellyfin; "Plex" (and who shares it) for Plex, never its address.
    static func detail(for server: ServerConfig) -> String {
        guard server.kind == .plex else { return server.displayAddress }
        if server.plex?.isOwned == false, let owner = server.plex?.sourceTitle, !owner.isEmpty {
            return String(localized: "Plex · Shared by \(AccountName.shown(owner))")
        }
        return String(localized: "Plex")
    }

    private static func named(_ name: String, _ account: String) -> String {
        let account = AccountName.shown(account)
        guard !account.isEmpty else { return name }
        return String(localized: "\(name) · \(account)")
    }
}

/// A saved server in a menu that switches servers.
struct ServerSwitcherEntry: Identifiable, Equatable {
    let server: ServerConfig
    /// "Server · account".
    let title: String
    /// The whole address; nil when the title is enough.
    let address: String?
    /// The address as the menu shows it: a long one is cut in the middle.
    let shownAddress: String?

    var id: String { server.id }

    /// Everything on one line, the address in full.
    var oneLine: String { address.map { "\(title) · \($0)" } ?? title }
}

extension PlexServerChoice {
    /// The choices this Plex account has not saved yet. Shared by the sign-in
    /// picker and Switch Server, so both agree on what "already added" means.
    static func unsaved(_ choices: [PlexServerChoice], saved: [ServerConfig],
                        accountUUID: String?) -> [PlexServerChoice] {
        choices.filter { choice in
            !saved.contains { server in
                server.kind == .plex && server.plex?.machineIdentifier == choice.id
                    && server.plex?.accountUUID == accountUUID
            }
        }
    }
}

/// The Plex servers Switch Server offers beyond the saved ones: what plex.tv
/// lists for the signed-in Plex account, less those already saved. Warmed
/// once after launch and when the switcher's button comes into reach, asked
/// again each time it opens; the last answer stays in memory so the menu
/// isn't empty while plex.tv answers (an open dialog or menu isn't reliably
/// rebuilt when it arrives). No Plex account, no call.
@MainActor
final class ServerSwitcherModel: ObservableObject {
    static let shared = ServerSwitcherModel()

    /// What adding a picked server failed with, for an alert; nil otherwise.
    @Published var failure: String?
    @Published private(set) var isAdding = false
    @Published private var plexChoices: [PlexServerChoice] = []
    /// Whose servers `plexChoices` are, so another account never sees them.
    private var choicesAccountUUID: String?
    /// When `plexChoices` was last answered, for `warm()`.
    private var answeredAt: Date?
    /// When plex.tv last failed: `warm()` backs off for 30 s (offline).
    private var failedAt: Date?
    private var failedAccountUUID: String?
    /// The account a refresh is asking for; another account's refresh
    /// arriving meanwhile runs once this one returns.
    private var refreshingAccountUUID: String?
    private var rerunAfterRefresh = false
    /// Clock for `warm()`; tests move it.
    var now: () -> Date = Date.init

    private let accountOverride: PlexAccountProviding?
    private let session: SessionManager

    /// `account` nil (the app) uses the session's Plex account store.
    init(account: PlexAccountProviding? = nil, session: SessionManager = .shared) {
        self.accountOverride = account
        self.session = session
    }

    private var account: PlexAccountProviding { accountOverride ?? session.plexAccountStore }

    /// The account's Plex servers that aren't saved yet, in plex.tv's order.
    var sharedPlexChoices: [PlexServerChoice] {
        guard account.token() != nil, let uuid = account.account?.uuid, uuid == choicesAccountUUID else { return [] }
        return PlexServerChoice.unsaved(plexChoices, saved: session.servers, accountUUID: uuid)
    }

    /// Once the launch session is restored: the first open already has rows.
    func warmAfterLaunch() async {
        await session.restoreSession()
        await refresh()
    }

    /// The switcher's button came into reach (focus, a sidebar appearing):
    /// asks plex.tv unless the last answer is under a minute old, or the
    /// last try failed under 30 s ago.
    func warm() async {
        if let answeredAt, now().timeIntervalSince(answeredAt) < 60,
           choicesAccountUUID == account.account?.uuid { return }
        if let failedAt, now().timeIntervalSince(failedAt) < 30,
           failedAccountUUID == account.account?.uuid { return }
        await refresh()
    }

    /// Asks plex.tv again. A failure shows no extra rows.
    func refresh() async {
        guard account.token() != nil, let uuid = account.account?.uuid else {
            plexChoices = []
            choicesAccountUUID = nil
            answeredAt = nil
            return
        }
        if let refreshingAccountUUID {
            if refreshingAccountUUID != uuid { rerunAfterRefresh = true }
            return
        }
        refreshingAccountUUID = uuid
        do {
            let fresh = try await account.servers()
            if account.account?.uuid == uuid {
                plexChoices = fresh
                choicesAccountUUID = uuid
                answeredAt = now()
                failedAt = nil
            } else {
                // Signed out or another account meanwhile: not theirs to show.
                plexChoices = []
                choicesAccountUUID = nil
                answeredAt = nil
            }
        } catch {
            plexChoices = []
            choicesAccountUUID = nil
            answeredAt = nil
            failedAt = now()
            failedAccountUUID = uuid
        }
        refreshingAccountUUID = nil
        if rerunAfterRefresh {
            rerunAfterRefresh = false
            await refresh()
        }
    }

    /// Adds the picked server and switches to it (`addPlexServers` activates
    /// what it adds). One already saved (added elsewhere meanwhile) is just
    /// switched to. False, with `failure` set, when it couldn't be added.
    @discardableResult
    func add(_ choice: PlexServerChoice) async -> Bool {
        guard !isAdding, let owner = account.account else { return false }
        isAdding = true
        defer { isAdding = false }
        do {
            let added = try await session.addPlexServers([choice], account: owner)
            if added == 0 { failure = PlexPickerText.couldntReach([choice]) }
            return added > 0
        } catch is CancellationError {
            return false
        } catch SessionError.duplicateServer {
            guard let saved = session.servers.first(where: {
                $0.kind == .plex && $0.plex?.machineIdentifier == choice.id && $0.plex?.accountUUID == owner.uuid
            }) else { return false }
            await session.switchServer(to: saved.id)
            return true
        } catch {
            failure = error.localizedDescription
            return false
        }
    }
}
