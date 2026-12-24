import Foundation

/// A list as the Lists page shows it.
struct SharedList: Identifiable, Hashable {
    let id: String
    let name: String
    /// Nil when nothing says who made it: "Shared list".
    let ownerId: String?
    /// The owner's name as the SashimiLists plugin reports it. Nil without
    /// the plugin; the name then comes from the user list.
    var ownerName: String?
    /// The server's OpenAccess, never a value set locally.
    let isPublic: Bool
    let imageTag: String?

    init(id: String, name: String, ownerId: String?, ownerName: String? = nil, isPublic: Bool, imageTag: String?) {
        self.id = id
        self.name = name
        self.ownerId = ownerId
        self.ownerName = ownerName
        self.isPublic = isPublic
        self.imageTag = imageTag
    }

    func with(name: String? = nil, isPublic: Bool? = nil) -> SharedList {  // swiftlint:disable:this discouraged_optional_boolean
        SharedList(id: id, name: name ?? self.name, ownerId: ownerId, ownerName: ownerName,
                   isPublic: isPublic ?? self.isPublic, imageTag: imageTag)
    }

    func isOwned(by userId: String?) -> Bool {
        guard let userId, let ownerId else { return false }
        return ownerId == userId
    }
}

/// What a list shows the current user.
struct ListContents: Equatable {
    /// The entries the user may see, in list order (parental limits applied
    /// by the server). Owner tools address these by `playlistItemId`.
    let entries: [BaseItemDto]
    /// One card per displayed title, after the series and repeat rules.
    let items: [BaseItemDto]

    /// What "seen" and "N new" compare. A series card's id is the series id.
    var displayIds: [String] { items.map(\.id) }

    /// The cover's posters, from the titles in display order.
    var coverIds: [String] { SharedLists.coverPosterIds(items.map(ListEntry.init(item:))) }

    static let empty = ListContents(entries: [], items: [])
}

enum AddToListResult: Equatable {
    case added
    case alreadyOnList
}

enum SharedListsError: LocalizedError, Equatable {
    case noEpisodes
    case unsupportedType

    var errorDescription: String? {
        switch self {
        case .noEpisodes: return String(localized: "This show has no episodes to add yet.")
        case .unsupportedType: return String(localized: "Only movies, shows and episodes can go on a list.")
        }
    }
}

/// The API side of shared lists (plan Milestone 2): Jellyfin playlists, the
/// self-share that records the creator, and each user's subscriptions in
/// DisplayPreferences. Every count comes from the filtered `/Items` listing,
/// never from `PlaylistDto.ItemIds`.
struct SharedListsService {
    let client: JellyfinClient

    init(client: JellyfinClient = .shared) {
        self.client = client
    }

    static func isGone(_ error: Error) -> Bool {
        if case JellyfinError.httpError(statusCode: 404) = error { return true }
        return false
    }

    // MARK: Lists

    /// Your lists and everyone's public ones. A list that vanishes between
    /// the listing and its sharing lookup is left out.
    func lists() async throws -> [SharedList] {
        let playlists = try await client.getPlaylists()
        return try await resolve(playlists).found
    }

    struct Lookup {
        var found: [SharedList] = []
        /// There, but looking them up went wrong (timeout, 500): only what the
        /// listing says about them is known.
        var failed: [SharedList] = []
        /// Not in the server's answer, or not found by themselves.
        /// `reallyGone` tells whether they are gone.
        var missing: [String] = []
    }

    /// The lists with these ids that this user can still see.
    func lists(ids: [String]) async throws -> Lookup {
        guard !ids.isEmpty else { return Lookup() }
        let playlists = try await client.getItemsForCards(itemIds: ids)
        // In the order asked for (the order subscribed), not the server's.
        let ordered = ids.compactMap { id in playlists.first { $0.id == id } }
        let (found, failed) = try await resolve(ordered)
        let known = Set((found + failed).map(\.id))
        return Lookup(found: found, failed: failed, missing: ids.filter { !known.contains($0) })
    }

    /// Those of `ids` that the server, asked again, doesn't have for this
    /// user: its lists load, this one isn't among them, and it is still not
    /// found by itself. A 404 alone can come from a proxy in front of the
    /// server. None when that can't be told.
    func reallyGone(_ ids: [String]) async -> Set<String> {
        guard !ids.isEmpty, let there = try? await client.getPlaylists() else { return [] }
        var gone: Set<String> = []
        for id in ids where !there.contains(where: { $0.id == id }) {
            do {
                _ = try await client.getItem(itemId: id)
            } catch where Self.isGone(error) {
                gone.insert(id)
            } catch {
                continue
            }
        }
        return gone
    }

    /// One list as the server has it now: owner (plugin's single call, else
    /// the fallbacks) and OpenAccess. For the list's own page.
    func refreshed(_ list: SharedList) async throws -> SharedList {
        let me = await client.currentUserId
        let pluginOwner = try? await client.getListOwner(playlistId: list.id)
        return try await resolve(id: list.id, name: list.name, imageTag: list.imageTag, pluginOwner: pluginOwner, me: me)
    }

    /// Owners come from one batch call to the SashimiLists plugin. Without
    /// the plugin (404 on the route, or any failure) each list falls back to
    /// its self-share, then to the owner self-check.
    private func resolve(_ playlists: [BaseItemDto]) async throws -> (found: [SharedList], failed: [SharedList]) {
        let me = await client.currentUserId
        let owners = (try? await client.getListOwners(playlistIds: playlists.map(\.id))) ?? [:]
        // One list whose lookup fails (timeout, 500) doesn't fail the whole
        // page; only when every lookup failed is it an error.
        return try await withThrowingTaskGroup(of: (Int, SharedList?, Error?).self) { group in
            for (index, playlist) in playlists.enumerated() {
                group.addTask {
                    do {
                        let list = try await resolve(
                            id: playlist.id, name: playlist.name, imageTag: playlist.imageTags?["Primary"],
                            pluginOwner: owners[playlist.id], me: me
                        )
                        return (index, list, nil)
                    } catch where Self.isGone(error) {
                        return (index, nil, nil)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        return (index, nil, error)
                    }
                }
            }
            var found: [(Int, SharedList)] = []
            var failed: [SharedList] = []
            var firstFailure: Error?
            for try await (index, list, failure) in group {
                if let list { found.append((index, list)) }
                if let failure {
                    firstFailure = firstFailure ?? failure
                    let playlist = playlists[index]
                    failed.append(SharedList(id: playlist.id, name: playlist.name, ownerId: nil, isPublic: false,
                                             imageTag: playlist.imageTags?["Primary"]))
                }
            }
            if found.isEmpty, let firstFailure { throw firstFailure }
            return (found.sorted { $0.0 < $1.0 }.map(\.1), failed)
        }
    }

    private func resolve(id: String, name: String, imageTag: String?, pluginOwner: ListOwner?, me: String?) async throws -> SharedList {
        let sharing = try await client.getPlaylistSharing(playlistId: id)
        var ownerId = SharedLists.owner(pluginOwnerId: pluginOwner?.userId, shares: sharing.shares)
        if ownerId == nil, let me, await isOwnerPerSelfCheck(listId: id, me: me) {
            ownerId = me
        }
        if let me, SharedLists.needsSelfShare(ownerId: ownerId, me: me, shares: sharing.shares) {
            // Put the wiped self-share back so clients without the plugin
            // still see who made it. Silent: the list works either way.
            try? await client.sharePlaylist(playlistId: id, userId: me, canEdit: true)
        }
        return SharedList(id: id, name: name, ownerId: ownerId, ownerName: pluginOwner?.name,
                          isPublic: sharing.openAccess, imageTag: imageTag)
    }

    private func isOwnerPerSelfCheck(listId: String, me: String) async -> Bool {
        SharedLists.isOwnerPerSelfCheck(try? await client.getPlaylistUser(playlistId: listId, userId: me))
    }

    /// The server's OpenAccess for a list.
    func isPublic(_ listId: String) async throws -> Bool {
        try await client.getPlaylistSharing(playlistId: listId).openAccess
    }

    /// The titles the list shows this user: S1:E1 entries become their series
    /// card and repeats show once.
    func contents(of listId: String) async throws -> ListContents {
        let entries = try await client.getPlaylistEntries(playlistId: listId)
        let display = SharedLists.displayEntries(entries.map(ListEntry.init(item:)))
        let seriesIds = display.filter(\.isSeries).map(\.id)
        let series = seriesIds.isEmpty ? [] : ((try? await client.getItemsForCards(itemIds: seriesIds)) ?? [])
        let items: [BaseItemDto] = display.compactMap { shown in
            if shown.isSeries {
                // The series may be hidden from this user while the pilot is
                // not; the pilot stands in rather than dropping the title.
                return series.first { $0.id == shown.id }
                    ?? entries.first { $0.seriesId == shown.id }
            }
            return entries.first { $0.id == shown.id }
        }
        return ListContents(entries: entries, items: items)
    }

    // MARK: Editing

    /// What goes on a list for `item`: itself, or a show's first episode
    /// (adding the series id would add every episode).
    func listEntry(for item: BaseItemDto) async throws -> BaseItemDto {
        switch item.type {
        case .movie, .episode, .video:
            return item
        case .series:
            let episodes = try await client.getEpisodes(seriesId: item.id)
            guard let anchor = SharedLists.seriesAnchor(episodes) else { throw SharedListsError.noEpisodes }
            return anchor
        default:
            throw SharedListsError.unsupportedType
        }
    }

    /// Creates a list owned by the current user. The self-share is what
    /// records the creator; without it the list would show as nobody's, so a
    /// failed share deletes the list again.
    ///
    /// Order matters (found by the Android build, verified on Jellyfin 12.4):
    /// a playlist created WITH items is re-saved by the server 1-3 s later
    /// from its pre-share state, which drops the self-share. So the list is
    /// created empty, shared with its creator, and only then given its first
    /// title.
    func create(name: String, isPublic: Bool, adding item: BaseItemDto?) async throws -> String {
        guard let userId = await client.currentUserId else { throw JellyfinError.notConfigured }
        var entry: BaseItemDto?
        if let item { entry = try await listEntry(for: item) }
        let listId = try await client.createPlaylist(name: name, itemIds: [], isPublic: isPublic)
        do {
            try await client.sharePlaylist(playlistId: listId, userId: userId, canEdit: true)
        } catch {
            try? await client.deleteItem(itemId: listId)
            throw error
        }
        if let entry {
            do {
                try await client.addToPlaylist(playlistId: listId, itemIds: [entry.id])
            } catch {
                // The caller sees a failure, so no empty (possibly public) list
                // may be left behind.
                try? await client.deleteItem(itemId: listId)
                throw error
            }
        }
        return listId
    }

    /// Adds `item` unless the list already shows it.
    func add(_ item: BaseItemDto, to listId: String) async throws -> AddToListResult {
        let entry = try await listEntry(for: item)
        let current = try await client.getPlaylistEntries(playlistId: listId)
        if SharedLists.contains(current.map(ListEntry.init(item:)), candidate: ListEntry(item: entry)) {
            return .alreadyOnList
        }
        try await client.addToPlaylist(playlistId: listId, itemIds: [entry.id])
        return .added
    }

    /// Whether the list already shows `item` (for the picker's "Already on
    /// this list"). A series is checked by its id, which is what its S1:E1
    /// entry displays as.
    func shows(_ item: BaseItemDto, in contents: ListContents) -> Bool {
        let candidate = ListEntry(item: item)
        if item.type == .series { return contents.displayIds.contains(item.id) }
        return SharedLists.contains(contents.entries.map(ListEntry.init(item:)), candidate: candidate)
    }

    /// Removes every entry the displayed title stands for, so a title added
    /// twice does not reappear.
    func remove(_ shown: BaseItemDto, from listId: String, contents: ListContents) async throws {
        let entryIds = contents.entries
            .filter { SharedLists.displayEntry(ListEntry(item: $0)).id == shown.id }
            .map { $0.playlistItemId ?? $0.id }
        guard !entryIds.isEmpty else { return }
        try await client.removeFromPlaylist(playlistId: listId, entryIds: entryIds)
    }

    /// Moves a displayed title to `index` among the list's entries.
    func move(_ shown: BaseItemDto, to index: Int, in listId: String, contents: ListContents) async throws {
        guard let entry = contents.entries.first(where: { SharedLists.displayEntry(ListEntry(item: $0)).id == shown.id }),
              index >= 0, index < contents.items.count else { return }
        // Display index → entry index: the entry that the title now at
        // `index` came from.
        let target = contents.items[index]
        let entryIndex = contents.entries.firstIndex { SharedLists.displayEntry(ListEntry(item: $0)).id == target.id } ?? index
        try await client.movePlaylistEntry(playlistId: listId, entryId: entry.playlistItemId ?? entry.id, to: entryIndex)
    }

    func rename(_ listId: String, to name: String) async throws {
        try await client.updatePlaylist(playlistId: listId, name: name, isPublic: nil)
    }

    func setPublic(_ listId: String, _ isPublic: Bool) async throws {
        try await client.updatePlaylist(playlistId: listId, name: nil, isPublic: isPublic)
    }

    /// Switches a list public or private and returns what the SERVER then
    /// says. Jellyfin 12.4 can undo the change about a second later (a queued
    /// refresh from an earlier add re-saves the old state), so the value is
    /// read again after `settle`; if the server reverted, the change is
    /// applied once more and read back.
    func setPublicVerified(_ listId: String, _ isPublic: Bool, settle: Duration = .seconds(2)) async throws -> Bool {
        try await setPublic(listId, isPublic)
        try await Task.sleep(for: settle)
        var current = try await self.isPublic(listId)
        if current != isPublic {
            try await setPublic(listId, isPublic)
            try await Task.sleep(for: settle)
            current = try await self.isPublic(listId)
        }
        return current
    }

    func delete(_ listId: String) async throws {
        try await client.deleteItem(itemId: listId)
    }

    // MARK: People

    func userNames() async throws -> [String: String] {
        Dictionary(try await client.getUsers().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Subscriptions

    func loadSubscriptions() async throws -> [ListSubscription] {
        let data = try await client.getDisplayPreferences(id: SharedLists.preferencesId, client: SharedLists.preferencesClient)
        return SharedLists.subscriptions(inDisplayPreferences: data)
    }

    /// Read, change, write back. The last write wins, which the design
    /// accepts; other keys in the same entry are kept.
    @discardableResult
    func updateSubscriptions(_ change: ([ListSubscription]) -> [ListSubscription]) async throws -> [ListSubscription] {
        let stored = try await client.getDisplayPreferences(id: SharedLists.preferencesId, client: SharedLists.preferencesClient)
        let updated = change(SharedLists.subscriptions(inDisplayPreferences: stored))
        let body = SharedLists.displayPreferencesBody(stored: stored, subscriptions: updated)
        try await client.saveDisplayPreferences(id: SharedLists.preferencesId, client: SharedLists.preferencesClient, body: body)
        return updated
    }
}
