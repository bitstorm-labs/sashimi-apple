import Foundation

/// A list's card on the Lists page.
struct ListCard: Identifiable, Hashable {
    let list: SharedList
    let ownerName: String?
    /// What this user sees on it (parental limits applied).
    let count: Int
    /// The cover's posters (`SharedLists.coverPosterIds`): up to three, drawn
    /// as a poster stack, or none.
    let coverIds: [String]
    /// Its titles could not be loaded, so `count` is unknown, not zero.
    var contentsFailed = false

    var id: String { list.id }

    /// "Public · 12 titles", or "Marge · 18 titles" for someone else's list.
    func subtitle(isOwn: Bool) -> String {
        let who = isOwn ? (list.isPublic ? String(localized: "Public") : String(localized: "Private")) : (ownerName ?? String(localized: "Shared list"))
        let what = contentsFailed ? String(localized: "Couldn't load titles") : ListText.titles(count)
        return "\(who) · \(what)"
    }
}

enum ListText {
    static func titles(_ count: Int) -> String {
        count == 1 ? String(localized: "1 title") : String(localized: "\(count) titles")
    }

    /// While a filter hides some: "5 of 12 titles".
    static func titles(_ shown: Int, of count: Int) -> String {
        count == 1 ? String(localized: "\(shown) of 1 title") : String(localized: "\(shown) of \(count) titles")
    }

    /// Over a list page's Spotlight: "Picks · 3 titles", or
    /// "Christmas Movies · Marge · 14 titles" for someone else's list.
    static func eyebrow(listName: String, ownerName: String?, isOwn: Bool, count: Int) -> String {
        [listName, isOwn ? nil : ownerName, titles(count)].compactMap { $0 }.joined(separator: " · ")
    }

    static let publicFootnote = String(localized: "Everyone on the server can find and subscribe to it.")
}

/// The Lists page: your lists and everyone's public ones.
@MainActor
final class ListsPageViewModel: ObservableObject {
    @Published private(set) var mine: [ListCard] = []
    @Published private(set) var others: [ListCard] = []
    @Published private(set) var isLoading = true
    @Published private(set) var failed = false

    private let service: SharedListsService
    private let store: SharedListsStore

    init(service: SharedListsService = SharedListsService(), store: SharedListsStore = .shared) {
        self.service = service
        self.store = store
    }

    func load() async {
        failed = false
        do {
            let userId = await service.client.currentUserId
            async let names: Void = store.loadUserNames()
            let lists = try await service.lists()
            _ = await names
            let cards = await withTaskGroup(of: (Int, ListCard).self) { group in
                for (index, list) in lists.enumerated() {
                    group.addTask { [service, store] in
                        let loaded = try? await service.contents(of: list.id)
                        let contents = loaded ?? .empty
                        let owner = await store.ownerName(of: list)
                        return (index, ListCard(list: list, ownerName: owner, count: contents.items.count,
                                                coverIds: contents.coverIds, contentsFailed: loaded == nil))
                    }
                }
                var cards: [(Int, ListCard)] = []
                for await card in group { cards.append(card) }
                return cards.sorted { $0.0 < $1.0 }.map(\.1)
            }
            mine = cards.filter { $0.list.isOwned(by: userId) }
            // Another user's list is only here when it is public; a private
            // list shared some other way is still someone else's.
            others = cards.filter { !$0.list.isOwned(by: userId) }
        } catch is CancellationError {
            return
        } catch {
            failed = mine.isEmpty && others.isEmpty
        }
        isLoading = false
    }

    /// Creates an empty list and returns it, or nil on failure.
    func create(name: String, isPublic: Bool) async -> SharedList? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            let id = try await service.create(name: trimmed, isPublic: isPublic, adding: nil)
            let userId = await service.client.currentUserId
            // Shown as the server has it, not as asked.
            let serverPublic = (try? await service.isPublic(id)) ?? isPublic
            let list = SharedList(id: id, name: trimmed, ownerId: userId, isPublic: serverPublic, imageTag: nil)
            mine.append(ListCard(list: list, ownerName: nil, count: 0, coverIds: []))
            return list
        } catch {
            return nil
        }
    }
}

/// One list's page. Opening a subscribed list marks what it shows as seen;
/// the titles that were new stay marked for this visit.
@MainActor
final class ListDetailViewModel: ObservableObject {
    @Published private(set) var list: SharedList
    @Published private(set) var contents: ListContents = .empty
    @Published private(set) var isLoading = true
    @Published private(set) var failed = false
    /// The list was deleted or made private while open.
    @Published private(set) var isGone = false
    @Published private(set) var newIds: Set<String> = []
    @Published private(set) var userId: String?
    /// A Public/Private switch is waiting for the server to confirm it.
    @Published private(set) var isChangingVisibility = false

    private let service: SharedListsService
    let store: SharedListsStore
    private let settle: Duration

    init(list: SharedList, service: SharedListsService = SharedListsService(), store: SharedListsStore = .shared,
         settle: Duration = .seconds(2)) {
        self.list = list
        self.service = service
        self.store = store
        self.settle = settle
    }

    var isOwner: Bool { list.isOwned(by: userId) }
    var isSubscribed: Bool { store.isSubscribed(list.id) }
    var ownerName: String? { store.ownerName(of: list) }

    /// Over the Spotlight: the list, who made it (someone else's), how many titles.
    var eyebrow: String {
        ListText.eyebrow(listName: list.name, ownerName: ownerName, isOwn: isOwner, count: contents.items.count)
    }

    func load() async {
        userId = await service.client.currentUserId
        if store.userNames.isEmpty { await store.loadUserNames() }
        // The owner (plugin, else self-share, else self-check) and the
        // server's Public/Private, whatever the card that opened it said.
        if let fresh = try? await service.refreshed(list) { list = fresh }
        do {
            let loaded = try await service.contents(of: list.id)
            contents = loaded
            failed = false
            if let seen = store.subscriptions.first(where: { $0.id == list.id })?.seen {
                newIds = newIds.union(loaded.displayIds.filter { !seen.contains($0) })
                await store.markSeen(list.id, current: loaded)
            }
        } catch where SharedListsService.isGone(error) {
            if await service.reallyGone([list.id]).contains(list.id) {
                isGone = true
                if isSubscribed { await store.unsubscribe(from: list.id) }
            } else {
                failed = contents.items.isEmpty
            }
        } catch is CancellationError {
            return
        } catch {
            failed = contents.items.isEmpty
        }
        isLoading = false
    }

    /// Whether the last `toggleSubscription()` failed; the message itself is localized.
    private(set) var lastToggleFailed = false

    /// Returns the message to show.
    func toggleSubscription() async -> String {
        if isSubscribed {
            let done = await store.unsubscribe(from: list.id)
            lastToggleFailed = !done
            return done ? String(localized: "Unsubscribed") : String(localized: "Couldn't unsubscribe")
        }
        let saved = await store.subscribe(to: list, current: contents)
        lastToggleFailed = !saved
        return saved ? String(localized: "Subscribed: it's on your Home screen") : String(localized: "Couldn't subscribe")
    }

    func rename(to name: String) async -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != list.name else { return false }
        do {
            try await service.rename(list.id, to: trimmed)
            list = list.with(name: trimmed)
            return true
        } catch {
            return false
        }
    }

    /// Switches Public/Private. What shows afterwards is what the server
    /// says (OpenAccess), never the value asked for: Jellyfin 12.4 can revert
    /// it a second later, which the service checks for and repairs once.
    func togglePublic() async -> Bool {
        let wanted = !list.isPublic
        isChangingVisibility = true
        defer { isChangingVisibility = false }
        do {
            let now = try await service.setPublicVerified(list.id, wanted, settle: settle)
            list = list.with(isPublic: now)
            return now == wanted
        } catch {
            if let now = try? await service.isPublic(list.id) { list = list.with(isPublic: now) }
            return false
        }
    }

    func remove(_ item: BaseItemDto) async -> Bool {
        do {
            try await service.remove(item, from: list.id, contents: contents)
            await reload()
            return true
        } catch {
            return false
        }
    }

    /// Moves a title by `offset` places (negative is earlier), clamped.
    func move(_ item: BaseItemDto, by offset: Int) async -> Bool {
        guard let from = contents.items.firstIndex(where: { $0.id == item.id }) else { return false }
        let target = min(max(from + offset, 0), contents.items.count - 1)
        guard target != from else { return false }
        do {
            try await service.move(item, to: target, in: list.id, contents: contents)
            await reload()
            return true
        } catch {
            return false
        }
    }

    func canMove(_ item: BaseItemDto, by offset: Int) -> Bool {
        guard let from = contents.items.firstIndex(where: { $0.id == item.id }) else { return false }
        let target = from + offset
        return target >= 0 && target < contents.items.count
    }

    func delete() async -> Bool {
        do {
            try await service.delete(list.id)
            if isSubscribed { await store.unsubscribe(from: list.id) }
            return true
        } catch {
            return false
        }
    }

    private func reload() async {
        if let loaded = try? await service.contents(of: list.id) {
            contents = loaded
            if isSubscribed { await store.markSeen(list.id, current: loaded) }
        }
    }
}

/// The Add to List picker for one title.
@MainActor
final class AddToListViewModel: ObservableObject {
    struct Choice: Identifiable, Equatable {
        let list: SharedList
        let count: Int
        let alreadyOn: Bool
        /// The list's titles could not be loaded, so `alreadyOn` is unknown.
        var contentsFailed = false

        var id: String { list.id }
        var detail: String {
            if contentsFailed { return String(localized: "Couldn't check this list") }
            return alreadyOn ? String(localized: "Already on this list") : "\(list.isPublic ? String(localized: "Public") : String(localized: "Private")) · \(count)"
        }
    }

    enum Subject: Equatable {
        case library(BaseItemDto)
        case seerr(SeerrTarget, year: Int?)
    }

    /// Where the title could go on the Watchlist.
    struct WatchlistChoice: Equatable {
        let count: Int
        let alreadyOn: Bool

        var detail: String { alreadyOn ? WatchlistText.alreadyOn : String(localized: "Private · \(count)") }
    }

    let subject: Subject
    @Published private(set) var choices: [Choice] = []
    @Published private(set) var watchlist: WatchlistChoice?
    @Published private(set) var isLoading = true
    @Published private(set) var isWorking = false
    /// Whether the last add or create put the title on a list; the message itself is localized.
    private(set) var lastActionSucceeded = false

    private let service: SharedListsService
    private let store: WatchlistStore

    init(item: BaseItemDto, service: SharedListsService = SharedListsService(), watchlist: WatchlistStore = .shared) {
        self.subject = .library(item)
        self.service = service
        self.store = watchlist
    }

    init(seerrTarget: SeerrTarget, year: Int?, watchlist: WatchlistStore = .shared) {
        self.subject = .seerr(seerrTarget, year: year)
        self.service = SharedListsService()
        self.store = watchlist
    }

    var titleName: String {
        switch subject {
        case .library(let item): return item.name
        case .seerr(let target, _): return target.title
        }
    }

    var title: String { String(localized: "Add “\(titleName)” to…") }

    /// A Seerr title isn't on the server, so only the Watchlist takes it.
    var offersLists: Bool {
        if case .seerr = subject { return false }
        return true
    }

    /// Only your own lists: nobody can add to someone else's.
    func load() async {
        async let watchlistRow: Void = loadWatchlist()
        if offersLists { await loadLists() }
        await watchlistRow
        isLoading = false
    }

    /// The Watchlist row: only with the plugin, and only for a title it takes.
    private func loadWatchlist() async {
        await store.refresh()
        await showWatchlist()
    }

    private func showWatchlist() async {
        guard store.isAvailable else { return }
        let ids: WatchlistIds
        let kind: WatchlistKind
        switch subject {
        case .seerr(let target, _):
            ids = WatchlistIds(tmdb: String(target.tmdbId))
            kind = target.kind == .movie ? .movie : .series
        case .library(let item):
            guard let found = await store.ids(for: item), let itemKind = Watchlist.kind(for: item.type) else { return }
            ids = found
            kind = itemKind
        }
        watchlist = WatchlistChoice(count: store.watchlist?.entries.count ?? 0, alreadyOn: store.contains(ids, kind: kind))
    }

    private func loadLists() async {
        guard case .library(let item) = subject else { return }
        let userId = await service.client.currentUserId
        let lists = ((try? await service.lists()) ?? []).filter { $0.isOwned(by: userId) }
        let service = service
        let loaded = await withTaskGroup(of: (Int, Choice).self) { group in
            for (index, list) in lists.enumerated() {
                group.addTask {
                    let contents = try? await service.contents(of: list.id)
                    let choice = Choice(list: list, count: contents?.items.count ?? 0,
                                        alreadyOn: contents.map { service.shows(item, in: $0) } ?? false,
                                        contentsFailed: contents == nil)
                    return (index, choice)
                }
            }
            var choices: [(Int, Choice)] = []
            for await choice in group { choices.append(choice) }
            return choices.sorted { $0.0 < $1.0 }.map(\.1)
        }
        choices = loaded
    }

    /// Returns the message to show.
    func addToWatchlist() async -> String {
        isWorking = true
        defer { isWorking = false }
        let message: String
        switch subject {
        case .library(let item): message = await store.add(item)
        case .seerr(let target, let year): message = await store.add(target, year: year)
        }
        await showWatchlist()
        // Newly added only, as before (the old check was the "Added" prefix);
        // "Already on Watchlist" stays an info toast and keeps the sheet open.
        lastActionSucceeded = message == WatchlistText.added
        return message
    }

    private var libraryItem: BaseItemDto? {
        if case .library(let item) = subject { return item }
        return nil
    }

    /// Returns the message to show.
    func add(to list: SharedList) async -> String {
        lastActionSucceeded = false
        guard let libraryItem else { return WatchlistText.onlyWatchlist }
        isWorking = true
        defer { isWorking = false }
        do {
            switch try await service.add(libraryItem, to: list.id) {
            case .added:
                lastActionSucceeded = true
                return String(localized: "Added to \(list.name)")
            case .alreadyOnList: return String(localized: "Already on \(list.name)")
            }
        } catch {
            return (error as? SharedListsError)?.errorDescription ?? String(localized: "Couldn't add to \(list.name)")
        }
    }

    /// Creates a list with this title on it. Returns the message to show.
    func create(name: String, isPublic: Bool) async -> String {
        lastActionSucceeded = false
        guard let libraryItem else { return WatchlistText.onlyWatchlist }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return String(localized: "Give the list a name") }
        isWorking = true
        defer { isWorking = false }
        do {
            _ = try await service.create(name: trimmed, isPublic: isPublic, adding: libraryItem)
            lastActionSucceeded = true
            return String(localized: "Added to \(trimmed)")
        } catch {
            return (error as? SharedListsError)?.errorDescription ?? String(localized: "Couldn't create the list")
        }
    }
}
