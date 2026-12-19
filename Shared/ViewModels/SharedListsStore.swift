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
    @Published private(set) var userNames: [String: String] = [:]
    /// False until the subscriptions have been read once for this user. Home
    /// syncs its rows only after that, so a slow or failed load never takes a
    /// list's row (and the place the user gave it) away.
    @Published private(set) var hasLoaded = false

    private let service: SharedListsService
    private var loadedUserId: String?
    /// Lists the last refresh found gone. One answer is not enough to drop a
    /// subscription (a proxy or plugin hiccup, a permission blip would lose it
    /// and its seen-state for good); the next refresh finding it gone again is.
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
        list.ownerName ?? list.ownerId.flatMap { userNames[$0] }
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
    /// answers 404 for (deleted, or made private) lose their row at once and
    /// are pruned from the saved subscriptions once two refreshes in a row
    /// find them gone.
    func refresh() async {
        let userId = await service.client.currentUserId
        if userId != loadedUserId {
            // Another user or server: nothing of the last one may show.
            subscriptions = []
            rows = [:]
            subscribedLists = []
            userNames = [:]
            hasLoaded = false
            goneOnce = []
            loadedUserId = userId
        }
        do {
            async let names = service.userNames()
            let subs = try await service.loadSubscriptions()
            subscriptions = subs
            let (found, missing) = try await service.lists(ids: subs.map(\.id))
            userNames = (try? await names) ?? userNames
            subscribedLists = found
            var loaded: [String: SubscribedListRow] = [:]
            var gone = missing
            for list in found {
                do {
                    let contents = try await service.contents(of: list.id)
                    let seen = subs.first { $0.id == list.id }?.seen ?? []
                    loaded[list.id] = row(list, contents: contents, seen: seen)
                } catch where SharedListsService.isGone(error) {
                    gone.append(list.id)
                } catch {
                    if let old = rows[list.id] { loaded[list.id] = old }
                }
            }
            rows = loaded
            hasLoaded = true
            subscribedLists.removeAll { gone.contains($0.id) }
            let confirmedGone = gone.filter(goneOnce.contains)
            goneOnce = Set(gone)
            if !confirmedGone.isEmpty {
                _ = await save { SharedLists.prune($0, missing: confirmedGone) }
            }
        } catch is CancellationError {
            return
        } catch {
            logger.error("Lists refresh failed: \(error.localizedDescription, privacy: .public)")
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
