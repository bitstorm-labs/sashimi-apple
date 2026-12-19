import Foundation

/// The current user's Watchlist, shared by every screen.
@MainActor
final class WatchlistStore: ObservableObject {
    static let shared = WatchlistStore()

    enum Availability: Equatable { case unknown, available, unavailable }

    /// A Plex account that differs from the one the Watchlist syncs with. The
    /// token waiting on the answer is held privately by the store.
    struct PendingSwitch: Identifiable, Equatable {
        let id: UUID
        let currentUsername: String
        let newUsername: String?
    }

    @Published private(set) var availability: Availability = .unknown
    @Published private(set) var watchlist: WatchlistResponse?
    @Published var pendingSwitch: PendingSwitch?
    @Published var notice: String?
    /// Why the last "Switch" didn't happen, while its question waits again.
    @Published private(set) var switchFailure: String?

    private let service: WatchlistService
    private var loadedUserId: String?
    private var loadedServer: URL?
    /// The Plex token a pending switch waits on. In memory only; never logged,
    /// stored or published.
    private var heldToken: HeldToken?

    /// A switch question's token, and the user and server it was asked for.
    private struct HeldToken {
        let switchId: UUID
        let token: String
        let scope: Scope
    }
    /// Bumped by each load; `landedGeneration` is the newest load whose answer
    /// was applied. An answer older than one already applied is dropped, but
    /// one whose newer loads are still on their way (or fail) still lands.
    private var refreshGeneration = 0
    private var landedGeneration = 0

    /// The active server's capabilities, read at each refresh.
    private let capabilities: @MainActor () -> ServerCapabilities

    init(service: WatchlistService = WatchlistService(),
         capabilities: @escaping @MainActor () -> ServerCapabilities = { SessionManager.shared.activeCapabilities }) {
        self.service = service
        self.capabilities = capabilities
    }

    var isAvailable: Bool { availability == .available }

    /// Which user on which server a call was made for. A result that comes
    /// back for another scope belongs to nobody and is dropped.
    private struct Scope: Equatable {
        let userId: String?
        let server: URL?
    }

    private func currentScope() async -> Scope {
        Scope(userId: await service.client.currentUserId, server: await service.client.currentServerURL)
    }

    /// Who the Watchlist calls are made for right now.
    func currentOwner() async -> (userId: String?, server: URL?) {
        let scope = await currentScope()
        return (scope.userId, scope.server)
    }

    /// Forgets everything of the current session: the Watchlist, the card, the
    /// link, a waiting switch question and its token, and any notice.
    func reset() {
        refreshGeneration += 1
        landedGeneration = refreshGeneration // anything still on its way is the last session's
        watchlist = nil
        availability = .unknown
        pendingSwitch = nil
        heldToken = nil
        notice = nil
        switchFailure = nil
        loadedUserId = nil
        loadedServer = nil
    }

    /// Reloads the Watchlist. Another user or server first loses everything of
    /// the last one. A failed load keeps what was there: a blip is not "no plugin".
    /// A slower, older load can't put back what a newer one (after a link,
    /// unlink or remove) already replaced.
    /// A server with no Watchlist (Plex) has none: unavailable at once, with
    /// no request and nothing of the last server's left.
    func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        guard capabilities().watchlist else {
            landedGeneration = generation
            watchlist = nil
            availability = .unavailable
            pendingSwitch = nil
            heldToken = nil
            notice = nil
            switchFailure = nil
            loadedUserId = nil
            loadedServer = nil
            return
        }
        let scope = await currentScope()
        if scope.userId != loadedUserId || scope.server != loadedServer {
            watchlist = nil
            availability = .unknown
            pendingSwitch = nil
            heldToken = nil
            notice = nil
            switchFailure = nil
            loadedUserId = scope.userId
            loadedServer = scope.server
        }
        let loaded: WatchlistResponse?
        do {
            loaded = try await service.load()
        } catch {
            return // Keep the previous values.
        }
        guard await currentScope() == scope, generation > landedGeneration else { return }
        landedGeneration = generation
        watchlist = loaded
        availability = loaded == nil ? .unavailable : .available
    }

    func contains(_ ids: WatchlistIds, kind: WatchlistKind) -> Bool {
        guard let entries = watchlist?.entries else { return false }
        return Watchlist.contains(entries, kind: kind, ids: ids)
    }

    func ids(for item: BaseItemDto) async -> WatchlistIds? {
        await service.ids(for: item)
    }

    func add(_ item: BaseItemDto) async -> String {
        await added { try await service.add(item) }
    }

    func add(_ target: SeerrTarget, year: Int?) async -> String {
        await added { try await service.add(target, year: year) }
    }

    private func added(_ request: () async throws -> WatchlistAddResponse) async -> String {
        do {
            let result = try await request()
            await refresh()
            return result.added ? WatchlistText.added : WatchlistText.alreadyOn
        } catch let error as WatchlistError {
            return error.localizedDescription
        } catch {
            return WatchlistText.couldntAdd
        }
    }

    func remove(_ entry: WatchlistEntry) async -> Bool {
        do {
            try await service.remove(entry)
        } catch {
            return false
        }
        await refresh()
        return true
    }

    func dismissCard() async {
        do {
            try await service.client.dismissWatchlistCard()
        } catch {
            return
        }
        await refresh()
    }

    /// Nil: the server couldn't be reached, or the user or server changed while
    /// waiting (the answer belongs to someone else and is dropped).
    func link(token: String, replace: Bool) async -> PlexLinkResult? {
        let scope = await currentScope()
        guard let result = try? await service.client.linkWatchlistPlex(token: token, replace: replace),
              await currentScope() == scope else { return nil }
        if case .linked = result { await refresh() }
        return result
    }

    func unlink() async -> Bool {
        do {
            try await service.client.unlinkWatchlistPlex()
        } catch {
            return false
        }
        await refresh()
        return true
    }

    /// The Requests sign-in's hand-off (`SeerrSession.plexTokenObserver`).
    /// Only on a Jellyfin server this person administers: the token goes to
    /// the server's plugin, which on someone else's server is theirs to read.
    /// Elsewhere the Watchlist's own Connect Plex asks first. Same rule as Roku.
    func autoLinkAfterRequestsSignIn(token: String, isAdministrator: Bool) async {
        guard isAdministrator else { return }
        await autoLink(token: token)
    }

    /// Links the Plex account the user just signed into Requests with. Silent
    /// unless it newly links or finds a different account already linked.
    func autoLink(token: String) async {
        let scope = await currentScope()
        if !(isAvailable && scope.userId == loadedUserId && scope.server == loadedServer) { await refresh() }
        guard isAvailable, await currentScope() == scope else { return }
        // Someone who disconnected Plex is never reconnected behind their back.
        guard watchlist?.plexOptedOut != true else { return }
        let wasLinked = watchlist?.plex != nil
        let result = await link(token: token, replace: false)
        guard await currentScope() == scope else { return }
        switch result {
        case .linked:
            if !wasLinked { notice = WatchlistText.nowSyncs }
        case .conflict(let current, let new):
            let switchId = UUID()
            heldToken = HeldToken(switchId: switchId, token: token, scope: scope)
            pendingSwitch = PendingSwitch(id: switchId, currentUsername: current, newUsername: new)
        case .rejected, .plexUnreachable, nil:
            break
        }
    }

    /// False when the switch didn't happen. If the server or Plex couldn't be
    /// reached the question stays, so the same "yes" can be tried again.
    func confirmSwitch() async -> Bool {
        guard let held = heldToken, let question = pendingSwitch, question.id == held.switchId else { return false }
        let scope = await currentScope()
        guard scope == held.scope else {
            // Asked for another user or server: their token is never sent here.
            declineSwitch()
            return false
        }
        heldToken = nil
        pendingSwitch = nil
        switchFailure = nil
        let result = await link(token: held.token, replace: true)
        if case .linked = result { return true }
        let unreachable = result == nil || result == .plexUnreachable
        if unreachable, await currentScope() == scope, heldToken == nil, pendingSwitch == nil {
            heldToken = held
            pendingSwitch = question
            switchFailure = WatchlistText.couldntReachPlex
        }
        return false
    }

    func declineSwitch() {
        heldToken = nil
        pendingSwitch = nil
        switchFailure = nil
    }
}
