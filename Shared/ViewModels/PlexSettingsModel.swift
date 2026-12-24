import Combine
import Foundation

/// Where the Watchlist's Plex link stands, as the Plex row shows it.
enum WatchlistLinkState: Equatable {
    /// No Watchlist plugin on the active server (or a Plex server is active).
    case hidden
    case notConnected
    case connected(username: String)
    case needsReconnect(username: String)
}

/// The Settings › Plex row. It reads the one link the Watchlist store holds
/// (and the shared Plex account), so a link, unlink, sign-in or
/// sign-out made anywhere shows here without another load.
@MainActor
final class PlexSettingsModel: ObservableObject {
    /// `.account` while signed in to the shared Plex account; otherwise the
    /// Watchlist's link as before.
    enum Row: Equatable {
        case hidden
        case notConnected
        case connected(username: String)
        case needsReconnect(username: String)
        case account(username: String, watchlist: WatchlistLinkState)
    }

    enum Action: Equatable { case connect, reconnect, disconnect, signOut }

    @Published private(set) var row: Row

    private let store: WatchlistStore
    private let account: PlexAccountStore?
    private var cancellables: Set<AnyCancellable> = []

    init(store: WatchlistStore = .shared, account: PlexAccountStore? = PlexAccountStore.sharedSignIn) {
        self.store = store
        self.account = account
        row = Self.row(
            link: Self.link(availability: store.availability, plex: store.watchlist?.plex),
            account: account?.account
        )
        // @Published fires before the change lands: read the new values from the sink.
        let accountPublisher = account.map { $0.$account.eraseToAnyPublisher() }
            ?? Just<PlexAccount?>(nil).eraseToAnyPublisher()
        Publishers.CombineLatest3(store.$availability, store.$watchlist, accountPublisher)
            .sink { [weak self] availability, watchlist, plexAccount in
                self?.row = Self.row(link: Self.link(availability: availability, plex: watchlist?.plex), account: plexAccount)
            }
            .store(in: &cancellables)
    }

    var status: String {
        switch row {
        case .hidden: return ""
        case .notConnected: return WatchlistText.notConnected
        case .connected(let username), .needsReconnect(let username): return WatchlistText.connectedAs(username)
        case .account(let username, _): return PlexAccountText.signedInAs(username)
        }
    }

    /// The Watchlist's part of an account row ("Watchlist: Connected as …"),
    /// nil when there is no Watchlist to speak of.
    var watchlistStatus: String? {
        guard case .account(_, let link) = row else { return nil }
        switch link {
        case .hidden: return nil
        case .notConnected: return "\(WatchlistText.name): \(WatchlistText.notConnected)"
        case .connected(let username), .needsReconnect(let username):
            return "\(WatchlistText.name): \(WatchlistText.connectedAs(username))"
        }
    }

    var actions: [Action] {
        switch row {
        case .hidden: return []
        case .notConnected: return [.connect]
        case .connected: return [.disconnect]
        case .needsReconnect: return [.reconnect, .disconnect]
        case .account(_, let link):
            switch link {
            case .hidden: return [.signOut]
            case .notConnected: return [.connect, .signOut]
            case .connected: return [.disconnect, .signOut]
            case .needsReconnect: return [.reconnect, .disconnect, .signOut]
            }
        }
    }

    /// The note under the row. Signed in to Plex, it says what the sign-in is
    /// for, and mentions the Watchlist only when there is one to keep in sync
    /// (none on a Plex server or without the plugin).
    var footer: String {
        guard case .account(_, let link) = row else { return WatchlistText.plexRowFooter }
        return link == .hidden ? PlexAccountText.footer : PlexAccountText.footerWithWatchlist
    }

    /// The row's one line on Apple TV: the status, then what selecting it does.
    var summary: String {
        guard let first = actions.first else { return status }
        return "\(status) · \(first.title)"
    }

    func load() async {
        await store.refresh()
    }

    func disconnect() async -> Bool {
        await store.unlink()
    }

    /// What "Sign out of Plex" would remove right now.
    func signOutImpact(servers: [ServerConfig], seerr: SeerrSession) -> SignOutImpact? {
        account?.impact(servers: servers, watchlistLinked: PlexAccountStore.isWatchlistLinked(store),
                        seerrSignedInWithPlex: seerr.signedInWithPlex)
    }

    /// The sign-out confirmation's text: one line per thing it removes, or
    /// that it only signs out here when it removes nothing else.
    func signOutMessage(servers: [ServerConfig], seerr: SeerrSession) -> String {
        guard let impact = signOutImpact(servers: servers, seerr: seerr) else { return "" }
        let lines = PlexAccountText.impactLines(impact)
        return lines.isEmpty ? PlexAccountText.signOutOnlyHere : lines.joined(separator: "\n")
    }

    /// False when nothing was signed out because the Watchlist couldn't be
    /// unlinked.
    func signOutEverywhere(session: SessionManager, seerr: SeerrSession) async -> Bool {
        guard let account else { return true }
        return await account.signOutEverywhere(session: session, watchlist: store, seerr: seerr)
    }

    private static func link(availability: WatchlistStore.Availability, plex: PlexLink?) -> WatchlistLinkState {
        guard availability == .available else { return .hidden }
        guard let plex else { return .notConnected }
        return plex.needsReconnect ? .needsReconnect(username: plex.username) : .connected(username: plex.username)
    }

    private static func row(link: WatchlistLinkState, account: PlexAccount?) -> Row {
        if let account { return .account(username: account.username, watchlist: link) }
        switch link {
        case .hidden: return .hidden
        case .notConnected: return .notConnected
        case .connected(let username): return .connected(username: username)
        case .needsReconnect(let username): return .needsReconnect(username: username)
        }
    }
}

/// Copy for the shared Plex account (Task 18 owns the wording).
enum PlexAccountText {
    static func signedInAs(_ username: String) -> String {
        let name = AccountName.shown(username)
        return name.isEmpty ? String(localized: "Signed in to Plex") : String(localized: "Signed in as \(name)")
    }
    static let signOut = String(localized: "Sign Out of Plex")
    static let footer = String(localized: "Signs you in to your Plex servers and Requests.")
    static let footerWithWatchlist =
        String(localized: "Signs you in to your Plex servers and Requests, and keeps your Watchlist in sync with your Plex watchlist.")
    static let signOutQuestion = String(localized: "Sign out of Plex?")
    /// The confirmation's line when signing out removes nothing else.
    #if os(tvOS)
    static let signOutOnlyHere = String(localized: "Signs you out of Plex on this Apple TV.")
    #else
    static let signOutOnlyHere = String(localized: "Signs you out of Plex on this device.")
    #endif

    /// One line per thing signing out removes.
    static func impactLines(_ impact: SignOutImpact) -> [String] {
        var lines: [String] = []
        let count = impact.plexServerNames.count
        if count > 0 { lines.append(count == 1 ? String(localized: "Removes 1 Plex server") : String(localized: "Removes \(count) Plex servers")) }
        if impact.unlinksWatchlist { lines.append(String(localized: "Disconnects your Watchlist from Plex")) }
        if impact.signsOutOfRequests { lines.append(String(localized: "Signs you out of Requests")) }
        return lines
    }
}

extension PlexSettingsModel.Action {
    var title: String {
        switch self {
        case .connect: return WatchlistText.connect
        case .reconnect: return WatchlistText.reconnect
        case .disconnect: return WatchlistText.disconnect
        case .signOut: return PlexAccountText.signOut
        }
    }
}
