import Foundation
import os

private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "SharedLists")

/// A subscribed list as its home row shows it.
struct SubscribedListRow: Identifiable, Equatable {
    let list: SharedList
    let ownerName: String?
    let contents: ListContents
    let seen: [String]
    /// The viewer made this list: the row reads "Your list: …".
    var isOwn = false

    var id: String { list.id }
    var title: String { SharedLists.rowTitle(listName: list.name, ownerName: ownerName, isOwn: isOwn) }
    var newCount: Int { SharedLists.newCount(displayIds: contents.displayIds, seen: seen) }

    func isNew(_ itemId: String) -> Bool { !seen.contains(itemId) }
}

/// The current user's subscriptions and their home rows, shared by every
/// screen. Home asks it to refresh and never waits on it: each row appears
/// when its list has loaded.
@MainActor
final class SharedListsStore: ObservableObject {
    static let shared = SharedListsStore()

    /// In the order the user subscribed.
    @Published private(set) var subscriptions: [ListSubscription] = []
    /// Keyed by list id. A list that failed to load or is gone has no row.
    @Published private(set) var rows: [String: SubscribedListRow] = [:]
    /// Lists the user subscribed to, with their names, for Home's row
    /// settings. Set on every refresh.
    @Published private(set) var subscribedLists: [SharedList] = []
    /// Subscribed lists that are there but have not loaded yet, so their names
    /// aren't known. A row Home already has for one stays as it is.
    @Published private(set) var unloadedListIds: Set<String> = []
    @Published private(set) var userNames: [String: String] = [:]
    /// False until the subscriptions have been read once for this user. Home
    /// syncs its rows only after that, so a slow or failed load never takes a
    /// list's row (and the place the user gave it) away.
    @Published private(set) var hasLoaded = false

    private let service: SharedListsService
    private var loadedUserId: String?
    private var loadedServer: URL?
    /// Bumped by each refresh; `landedGeneration` is the newest one applied.
    /// An answer older than one already applied is dropped (WatchlistStore's
    /// rule), so a slow refresh can't put back rows a newer one replaced.
    private var refreshGeneration = 0
    private var landedGeneration = 0

    /// Which user on which server a refresh asked about. The same user id on
    /// another server is another account.
    private struct Scope: Equatable {
        let userId: String?
        let server: URL?
    }

    private func currentScope() async -> Scope {
        Scope(userId: await service.client.currentUserId, server: await service.client.currentServerURL)
    }
    /// Lists the last refresh found gone (`SharedListsService.reallyGone`).
    /// Once is not enough to drop a subscription (a permission blip would lose
    /// it and its seen-state for good); the next refresh finding it gone again is.
    private var goneOnce: Set<String> = []

    init(service: SharedListsService = SharedListsService()) {
        self.service = service
    }

    var currentUserId: String? { loadedUserId }

    func isSubscribed(_ listId: String) -> Bool {
        subscriptions.contains { $0.id == listId }
    }

    /// The plugin's name for the owner, else the user list's.
    func ownerName(of list: SharedList) -> String? {
        (list.ownerName ?? list.ownerId.flatMap { userNames[$0] }).map(AccountName.shown)
    }

    /// A subscribed list's Home row title: "Your list: …" for your own.
    func rowTitle(of list: SharedList) -> String {
        SharedLists.rowTitle(listName: list.name, ownerName: ownerName(of: list), isOwn: list.isOwned(by: loadedUserId))
    }

    private func row(_ list: SharedList, contents: ListContents, seen: [String]) -> SubscribedListRow {
        SubscribedListRow(list: list, ownerName: ownerName(of: list), contents: contents, seen: seen,
                          isOwn: list.isOwned(by: loadedUserId))
    }

    /// Reloads the subscriptions and every subscribed list. Lists the server
    /// no longer has for this user (deleted, or made private) lose their row at
    /// once and are pruned from the saved subscriptions once two refreshes in a
    /// row find them gone. A list that only failed to load keeps its row.
    func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        let scope = await currentScope()
        if scope.userId != loadedUserId || scope.server != loadedServer {
            forgetLists()
            loadedUserId = scope.userId
            loadedServer = scope.server
        }
        do {
            async let names = service.userNames()
            let subs = try await service.loadSubscriptions()
            let (found, missing) = try await service.lists(ids: subs.map(\.id))
            let loadedNames = try? await names
            var loaded: [String: SubscribedListRow] = [:]
            var notFound = missing
            var contentsById: [String: ListContents] = [:]
            let outcomes = await contentsOutcomes(of: found)
            for list in found {
                switch outcomes[list.id] {
                case .success(let contents):
                    contentsById[list.id] = contents
                case .failure(let error) where SharedListsService.isGone(error):
                    notFound.append(list.id)
                default:
                    break
                }
            }
            let gone = await service.reallyGone(notFound)
            // Everything above awaited: apply only for the user and server it
            // was asked for, and only if no newer refresh already landed.
            // Applied piecemeal, a user switch mid-refresh showed the last
            // user's lists to the next one.
            guard await currentScope() == scope, generation > landedGeneration else { return }
            landedGeneration = generation
            subscriptions = subs
            userNames = loadedNames ?? userNames
            for (id, contents) in contentsById {
                guard let list = found.first(where: { $0.id == id }) else { continue }
                loaded[id] = row(list, contents: contents, seen: subs.first { $0.id == id }?.seen ?? [])
            }
            let shown = subs.map(\.id).filter { !gone.contains($0) }
            for id in shown where loaded[id] == nil { loaded[id] = rows[id] }
            rows = loaded
            let known = shown.compactMap { id in
                found.first { $0.id == id } ?? subscribedLists.first { $0.id == id }
            }
            // First: Home follows `subscribedLists` as soon as it changes.
            unloadedListIds = Set(shown).subtracting(known.map(\.id))
            subscribedLists = known
            hasLoaded = true
            let confirmedGone = gone.filter(goneOnce.contains)
            goneOnce = gone
            if !confirmedGone.isEmpty {
                _ = await save { SharedLists.prune($0, missing: Array(confirmedGone)) }
            }
        } catch is CancellationError {
            return
        } catch {
            // Keep what is shown: a blip is not "no lists".
            logger.error("Lists refresh failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Another user or server: nothing of the last one may show.
    private func forgetLists() {
        subscriptions = []
        rows = [:]
        subscribedLists = []
        unloadedListIds = []
        userNames = [:]
        hasLoaded = false
        goneOnce = []
    }

    /// Every list's contents, fetched at once (each is a request, and the
    /// refresh runs whenever the rows go stale).
    private func contentsOutcomes(of lists: [SharedList]) async -> [String: Result<ListContents, Error>] {
        let service = service
        return await withTaskGroup(of: (String, Result<ListContents, Error>).self) { group in
            for list in lists {
                group.addTask {
                    do {
                        return (list.id, .success(try await service.contents(of: list.id)))
                    } catch {
                        return (list.id, .failure(error))
                    }
                }
            }
            var all: [String: Result<ListContents, Error>] = [:]
            for await (id, outcome) in group { all[id] = outcome }
            return all
        }
    }

    /// Subscribes with everything currently on the list already seen.
    @discardableResult
    func subscribe(to list: SharedList, current: ListContents) async -> Bool {
        guard await save({ SharedLists.subscribe($0, id: list.id, current: current.displayIds) }) else { return false }
        if !subscribedLists.contains(where: { $0.id == list.id }) { subscribedLists.append(list) }
        rows[list.id] = row(list, contents: current, seen: current.displayIds)
        return true
    }

    @discardableResult
    func unsubscribe(from listId: String) async -> Bool {
        guard await save({ SharedLists.unsubscribe($0, id: listId) }) else { return false }
        subscribedLists.removeAll { $0.id == listId }
        unloadedListIds.remove(listId)
        rows[listId] = nil
        return true
    }

    /// Opening a subscribed list replaces what was seen with what is shown.
    func markSeen(_ listId: String, current: ListContents) async {
        guard let sub = subscriptions.first(where: { $0.id == listId }),
              sub.seen != current.displayIds else { return }
        _ = await save { SharedLists.markSeen($0, id: listId, current: current.displayIds) }
        if let row = rows[listId] {
            rows[listId] = self.row(row.list, contents: current, seen: current.displayIds)
        }
    }

    /// Loads the creator names for the Lists page.
    func loadUserNames() async {
        if let names = try? await service.userNames() { userNames = names }
    }

    private func save(_ change: @escaping ([ListSubscription]) -> [ListSubscription]) async -> Bool {
        do {
            subscriptions = try await service.updateSubscriptions(change)
            return true
        } catch {
            logger.error("Saving list subscriptions failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
