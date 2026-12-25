import Foundation
import Combine
import os
#if os(tvOS)
import TVServices
#endif

private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "HomeViewModel")

@MainActor
final class HomeViewModel: ObservableObject {
    @Published var continueWatchingItems: [BaseItemDto] = []
    @Published var continueWatchingLibraryNames: [String: String] = [:]  // itemId -> libraryName
    @Published var heroItems: [BaseItemDto] = []
    @Published var heroItemLibraryNames: [String: String] = [:]  // itemId -> libraryName
    /// itemId -> libraryId, so a row hidden in Settings leaves the hero (#836).
    @Published var heroItemLibraryIds: [String: String] = [:]
    @Published var libraries: [JellyfinLibrary] = []
    @Published var isLoading = false
    @Published var error: Error?
    /// Bumped by every reload that got through. Rows that fetch their own
    /// items (Recently Added) reload on it, so they follow the same refreshes
    /// as the rest of Home: back from the player, the timer, a watched mark.
    @Published private(set) var contentRevision = 0
    private var hasLoadedOnce = false

    /// The outcome of the last "Remove from Continue Watching", for the
    /// view's confirmation toast (and its Undo).
    @Published var removalNotice: ContinueWatchingRemovalNotice?

    /// Read on every load, not once at init: the view model outlives a
    /// server switch (`@StateObject`), and Home must follow the active server.
    private let clientProvider: @MainActor () -> any MediaLibraryClient
    private var client: any MediaLibraryClient { clientProvider() }
    private let hideStore: ContinueWatchingHideStore
    private let reportDelivery: PlaybackReportDelivery

    /// `hideStore` and `reportDelivery`: nil means the shared one.
    init(
        clientProvider: @escaping @MainActor () -> any MediaLibraryClient = { SessionManager.shared.currentClient },
        hideStore: ContinueWatchingHideStore? = nil,
        reportDelivery: PlaybackReportDelivery? = nil
    ) {
        self.clientProvider = clientProvider
        self.hideStore = hideStore ?? .shared
        self.reportDelivery = reportDelivery ?? .shared
    }

    /// Always this one client (tests, and screens tied to one server).
    convenience init(
        client: any MediaLibraryClient, hideStore: ContinueWatchingHideStore? = nil, reportDelivery: PlaybackReportDelivery? = nil
    ) {
        self.init(clientProvider: { client }, hideStore: hideStore, reportDelivery: reportDelivery)
    }

    /// When Home last loaded successfully, so a return to Home (or to the
    /// app) can tell whether what it shows may be out of date.
    private(set) var lastLoadedAt: Date?
    /// The server said which libraries there are, even if it was none:
    /// `libraries` alone doesn't change then.
    @Published private(set) var hasLibraryList = false
    /// Injectable clock for tests.
    var now: () -> Date = Date.init
    /// Older than this, Home reloads when it comes back on screen.
    nonisolated static let staleAfter: TimeInterval = 15
    #if os(tvOS)
    /// Shared with the Top Shelf extension. iOS has no such extension and no
    /// app-group entitlement, so the write is tvOS-only (#311).
    private static let appGroupIdentifier = TopShelfItem.appGroupIdentifier
    #endif

    private let dateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private let dateFormatterNoFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    func loadContent() async {
        isLoading = true
        error = nil

        do {
            // One client for the whole load: a server switch mid-load must not
            // mix two servers' rows.
            let client = self.client
            let snapshotKey = await HomeSnapshots.key(for: client)
            showSnapshotIfEmpty(snapshotKey)
            // Nothing below waits on more than it needs: the libraries and
            // each one's latest items load while Continue Watching does, the
            // library rows (which load their own items) go up as soon as the
            // libraries are known, not when the slowest library's latest
            // items arrive, and the row's names load while the hero waits for
            // every library. One stage after another made a cold Plex Home
            // the sum of every round trip.
            let librariesTask = Task { try await client.getLibraryViews().filter(Self.isMediaLibrary) }
            let latestTask = Task { await Self.latest(for: try await librariesTask.value, using: client) }
            defer {
                librariesTask.cancel()
                latestTask.cancel()
            }
            // Continue Watching is one row, not Home: when only its requests
            // fail, the libraries and hero still load and the row keeps what
            // it showed. Throwing here used to leave Home on its error state
            // with libraries that had loaded fine.
            var continueWatchingLoaded = true
            do {
                continueWatchingItems = try await loadContinueWatching(using: client)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continueWatchingLoaded = false
                logger.error("Continue Watching failed to load: \(error.localizedDescription, privacy: .public)")
            }
            let loadedLibraries = try await librariesTask.value
            libraries = loadedLibraries
            hasLibraryList = true

            #if os(tvOS)
            if continueWatchingLoaded { saveContinueWatchingForTopShelf(using: client) }
            #endif
            async let names: Void = loadContinueWatchingLibraryNames(using: client)
            applyHeroItems((try? await latestTask.value) ?? [], libraries: loadedLibraries)
            await names
            // Not on the first load: the rows load themselves as they appear,
            // and a bump at its end would fetch every row a second time.
            if hasLoadedOnce { contentRevision &+= 1 }
            hasLoadedOnce = true
            // A failed row is still stale: the next return to Home retries it,
            // and the snapshot keeps the last complete Home.
            if continueWatchingLoaded {
                lastLoadedAt = now()
                saveSnapshot(snapshotKey)
            }
        } catch {
            self.error = error
        }

        isLoading = false
    }

    /// The server's ranked row when it has the Continue Watching plugin, so every
    /// client shows the same order; otherwise the row is merged here.
    func loadContinueWatching() async throws -> [BaseItemDto] {
        try await loadContinueWatching(using: client)
    }

    private func loadContinueWatching(using client: any MediaLibraryClient) async throws -> [BaseItemDto] {
        let row = try await loadUnfilteredContinueWatching(using: client)
        // Series the user removed from the row (#742). The plugin already
        // leaves out the ones it holds; applying the local list to its row
        // too is harmless and covers hides made while it was missing.
        guard let scope = await ContinueWatchingHideStore.scope(for: client) else { return row }
        let (visible, live) = ContinueWatchingRemoval.filter(row, hidden: hideStore.entries(scope: scope))
        hideStore.replace(live, scope: scope)
        return visible
    }

    private func loadUnfilteredContinueWatching(using client: any MediaLibraryClient) async throws -> [BaseItemDto] {
        if let row = try? await client.getContinueWatching() {
            return row.filter(\.isPlayable)
        }

        async let resumeItems = client.getResumeItems()
        async let nextUpItems = client.getNextUp()
        // Optional: without it the row still loads, just ordered as before.
        async let recentlyPlayed = try? client.getRecentlyPlayedEpisodes()
        let (resume, nextUp) = try await (resumeItems, nextUpItems)
        return mergeAndSortContinueItems(
            resume: resume,
            nextUp: nextUp,
            seriesLastPlayed: seriesLastPlayed(from: await recentlyPlayed ?? [])
        )
    }

    private func loadContinueWatchingLibraryNames(using client: any MediaLibraryClient) async {
        var libraryNames: [String: String] = [:]

        let seriesIds = Set(continueWatchingItems.compactMap { item -> String? in
            if item.type == .episode { return item.seriesId }
            return item.id
        })

        // Concurrent, not serial. Continue Watching holds up to 20 items, so
        // this was up to 20 sequential round-trips gating the first render --
        // ~0.9s on a 30ms LAN, ~3.5s at 120ms. Nothing here depends on the
        // previous iteration.
        let resolved = await withTaskGroup(of: (String, String)?.self) { group in
            for seriesId in seriesIds {
                group.addTask { [client] in
                    do {
                        let ancestors = try await client.getItemAncestors(itemId: seriesId)
                        guard let library = ancestors.first(where: { $0.type == .collectionFolder }) else { return nil }
                        return (seriesId, library.name)
                    } catch {
                        // Non-fatal: the row just renders without a library name
                        return nil
                    }
                }
            }
            var out: [String: String] = [:]
            for await result in group {
                if let (seriesId, name) = result { out[seriesId] = name }
            }
            return out
        }

        for item in continueWatchingItems {
            let key = item.type == .episode ? item.seriesId : item.id
            if let key, let name = resolved[key] {
                libraryNames[item.id] = name
            }
        }

        continueWatchingLibraryNames = libraryNames
    }

    #if os(tvOS)
    /// Empties the Top Shelf's Continue Watching row. A server without Top
    /// Shelf support (Plex) must not leave the last Jellyfin account's rows.
    static func clearTopShelf() {
        guard let defaults = UserDefaults(suiteName: appGroupIdentifier) else { return }
        TopShelfItem.store([], in: defaults)
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    private func saveContinueWatchingForTopShelf(using client: any MediaLibraryClient) {
        // Before the serverURL guard: Plex activation removes that key, and
        // returning there would keep the stale Jellyfin rows.
        guard client.capabilities.topShelf else {
            Self.clearTopShelf()
            return
        }
        guard let defaults = UserDefaults(suiteName: Self.appGroupIdentifier),
              let serverURL = UserDefaults.standard.string(forKey: "serverURL") else { return }

        let items: [TopShelfItem] = continueWatchingItems.prefix(10).compactMap { item in
            let seriesHasBackdrop = item.parentBackdropImageTags?.isEmpty == false
            let imageId: String
            let imageType: String

            switch item.type {
            case .episode:
                imageId = seriesHasBackdrop ? (item.seriesId ?? item.id) : item.id
                imageType = seriesHasBackdrop ? "Backdrop" : "Primary"
            case .video:
                imageId = item.id
                imageType = "Primary"
            default:
                imageId = item.id
                imageType = "Backdrop"
            }

            guard let imageURL = client.syncImageURL(
                itemId: imageId,
                imageType: imageType,
                maxWidth: 1920,
                tag: item.imageTag(for: imageType, itemId: imageId),
                serverURL: URL(string: serverURL)
            ) else { return nil }

            return TopShelfItem(
                id: item.id,
                name: item.type == .episode ? (item.seriesName ?? item.name) : item.name,
                imageURL: imageURL.absoluteString,
                progress: item.progressPercent
            )
        }

        TopShelfItem.store(items, in: defaults)
        TVTopShelfContentProvider.topShelfContentDidChange()
    }
    #endif

    func refresh() async {
        await loadContent()
    }

    /// Whether Home's content may be out of date: never loaded, or loaded
    /// longer ago than `maxAge`. Something watched on another device only
    /// shows up after a reload.
    func isStale(maxAge: TimeInterval = HomeViewModel.staleAfter) -> Bool {
        guard let lastLoadedAt else { return true }
        return now().timeIntervalSince(lastLoadedAt) >= maxAge
    }

    /// What Home shows is out of date (a watched mark made over it): the next
    /// `refreshIfStale` reloads, however recent the last load.
    func markStale() {
        lastLoadedAt = nil
    }

    #if DEBUG
    /// Test hook: pretend Home last loaded at `date`.
    func setLastLoadedForTesting(_ date: Date?) {
        lastLoadedAt = date
    }
    #endif

    /// Reload when Home comes back on screen or the app returns to the
    /// foreground, unless it loaded moments ago or a load is under way.
    func refreshIfStale(maxAge: TimeInterval = HomeViewModel.staleAfter) async {
        guard !isLoading, isStale(maxAge: maxAge) else { return }
        await loadContent()
    }

    /// A Continue Watching candidate paired with the activity date it sorts on.
    private struct ContinueCandidate {
        let item: BaseItemDto
        let date: Date
        /// Resume items win date ties — see the sort below.
        let isResume: Bool
    }

    // Internal rather than private so the rule below is testable. The dedupe
    // test that predates this re-implemented the loop inside the test and
    // proved nothing about this method.
    /// Each series' latest finished episode, from a newest-first list.
    func seriesLastPlayed(from episodes: [BaseItemDto]) -> [String: Date] {
        var dates: [String: Date] = [:]
        for episode in episodes {
            guard let seriesId = episode.seriesId,
                  let played = parseDate(episode.userData?.lastPlayedDate) else { continue }
            dates[seriesId] = max(dates[seriesId] ?? played, played)
        }
        return dates
    }

    func mergeAndSortContinueItems(
        resume: [BaseItemDto],
        nextUp: [BaseItemDto],
        seriesLastPlayed: [String: Date] = [:]
    ) -> [BaseItemDto] {
        // Only things that can be played belong here. The resume endpoint,
        // asked without a media filter, also returns Seasons and Series whose
        // children are partly watched; the request now filters, but a folder
        // must never reach this row whatever the server sends.
        let resume = resume.filter(\.isPlayable)
        let nextUp = nextUp.filter(\.isPlayable)

        // Both APIs return items sorted by activity:
        // - Resume: by DatePlayed descending (most recently played partial episode first)
        // - NextUp: by series activity (most recently finished series first)
        //
        // Strategy: Merge using a two-pointer approach, comparing dates.
        // For Resume items: use their lastPlayedDate
        // For NextUp items: use current time based on position (trust the API order)

        // Give every candidate a real, comparable activity date.
        //
        // Resume items carry their own lastPlayedDate. NextUp items usually do
        // too (Jellyfin returns the in-progress episode), but a genuinely
        // unstarted "next" episode has none — so carry the previous NextUp
        // item's date forward a second at a time. NextUp is already ordered by
        // series activity, which keeps each undated item beside its neighbours.
        //
        // NextUp used to be stamped with `now`, which is newer than every real
        // timestamp, so all of NextUp sorted ahead of all of Resume. Episodes
        // still looked right (most reach the row via NextUp), but a movie —
        // Resume-only, and with no seriesId to dedupe against — always landed
        // behind the entire NextUp block no matter how recently it was played.
        var candidates: [ContinueCandidate] = resume.map { item in
            ContinueCandidate(
                item: item,
                date: parseDate(item.userData?.lastPlayedDate) ?? .distantPast,
                isResume: true
            )
        }

        // An undated NextUp item takes its series' last finished episode —
        // the show just binged leads, even though its next episode is
        // unstarted. Without that date it is anchored just below the newest
        // real activity, not at `now`. Stamped `now`, an unstarted "next"
        // episode (a show not touched in days) outranked the episode the user
        // had just stopped part-way — and when it was the same series, the
        // dedupe below dropped the part-watched episode from the row (#628).
        // Anchoring alone put a binged show behind whatever else carried a
        // date, however old.
        let newestKnown = (resume.map(\.userData?.lastPlayedDate) + nextUp.map(\.userData?.lastPlayedDate))
            .compactMap { parseDate($0) }
            .max()
        // A NextUp item's own date can be stale: an episode opened weeks ago
        // keeps that date while the user binges the season before it. So it
        // ranks by its own date or its series' last watch, whichever is newer.
        var carried = newestKnown ?? Date()
        for item in nextUp {
            let own = parseDate(item.userData?.lastPlayedDate)
            let series = item.seriesId.flatMap { seriesLastPlayed[$0] }
            if let played = [own, series].compactMap({ $0 }).max() {
                carried = played
            } else {
                carried = carried.addingTimeInterval(-1)
            }
            candidates.append(ContinueCandidate(item: item, date: carried, isResume: false))
        }

        // Newest first. Resume wins ties so a part-watched episode is offered
        // for resuming rather than skipped past to the next one.
        candidates.sort { lhs, rhs in
            lhs.date == rhs.date ? (lhs.isResume && !rhs.isResume) : (lhs.date > rhs.date)
        }

        var merged: [BaseItemDto] = []
        var seenSeriesIds = Set<String>()
        var seenIds = Set<String>()

        for candidate in candidates {
            let item = candidate.item

            // Skip duplicates
            guard !seenIds.contains(item.id) else { continue }

            // Skip if we already have an item from this series
            if let seriesId = item.seriesId {
                guard !seenSeriesIds.contains(seriesId) else { continue }
                seenSeriesIds.insert(seriesId)
            }

            seenIds.insert(item.id)
            merged.append(item)

            if merged.count >= 20 { break }
        }

        return merged
    }

    private func parseDate(_ dateString: String?) -> Date? {
        guard let dateString else { return nil }
        if let date = dateFormatter.date(from: dateString) {
            return date
        }
        return dateFormatterNoFraction.date(from: dateString)
    }

    nonisolated private static func isMediaLibrary(_ library: JellyfinLibrary) -> Bool {
        guard let collectionType = library.collectionType?.lowercased() else { return true }
        return ["movies", "tvshows", "mixed", "homevideos"].contains(collectionType)
    }
}

private extension BaseItemDto {
    /// Not a folder. Everything else — episodes, movies, plain videos, and an
    /// unknown type the server may add later — is given the benefit of the doubt.
    var isPlayable: Bool {
        switch type {
        case .season, .series, .boxSet, .folder, .photoAlbum, .collectionFolder: return false
        default: return true
        }
    }
}

// MARK: - Hero row

extension HomeViewModel {
    /// One library's latest-media result, tagged with its position so the
    /// concurrent fetches can be put back into the original library order.
    private struct LibraryLatest: Sendable {
        let index: Int
        let items: [BaseItemDto]
    }

    /// Each library's latest items, concurrently but returned in the
    /// ORIGINAL library order: the hero rotation should not reorder itself
    /// based on which server response happened to land first.
    nonisolated private static func latest(
        for libraries: [JellyfinLibrary], using client: any MediaLibraryClient
    ) async -> [LibraryLatest] {
        await withTaskGroup(of: LibraryLatest?.self) { group in
            for (index, library) in libraries.enumerated() {
                group.addTask {
                    do {
                        let items = try await client.getLatestMedia(parentId: library.id, limit: 10, groupItems: false)
                        return LibraryLatest(index: index, items: items)
                    } catch {
                        // Non-fatal: this library is just missing from the rotation
                        return nil
                    }
                }
            }
            var out: [LibraryLatest] = []
            for await result in group {
                if let result { out.append(result) }
            }
            return out.sorted { $0.index < $1.index }
        }
    }

    private func applyHeroItems(_ perLibrary: [LibraryLatest], libraries: [JellyfinLibrary]) {
        var allHeroItems: [BaseItemDto] = []
        var libraryNames: [String: String] = [:]
        var libraryIds: [String: String] = [:]
        for entry in perLibrary {
            let library = libraries[entry.index]
            for item in entry.items {
                libraryNames[item.id] = library.name
                libraryIds[item.id] = library.id
            }
            allHeroItems.append(contentsOf: entry.items.prefix(5))
        }

        // Shuffled only on the FIRST load. Reshuffling on every refresh
        // republished a reordered array while the view's currentIndex stayed
        // put, so the hero cut to an unrelated title every 30 seconds,
        // off-cadence from its own 6-second rotation -- and the .id(currentItem.id)
        // change tore down and re-downloaded the backdrop each time.
        if heroItems.isEmpty {
            heroItems = allHeroItems.shuffled()
        } else {
            heroItems = allHeroItems
        }
        heroItemLibraryNames = libraryNames
        heroItemLibraryIds = libraryIds
    }
}

// MARK: - Remove from Continue Watching (#742)

extension HomeViewModel {
    /// Take an item out of Continue Watching: the card goes at once, then the
    /// server is told and the row reloads. See `ContinueWatchingRemoval`.
    @discardableResult
    func removeFromContinueWatching(_ item: BaseItemDto) async -> ContinueWatchingRemovalReceipt? {
        let client = self.client
        let serverID = reportDelivery.sessionManager.activeServerId
        continueWatchingItems.removeAll { $0.id == item.id }
        // A switch away before the server answers must not bring it back.
        await refreshSnapshot(using: client)
        let plan = ContinueWatchingRemoval.plan(for: item)
        var receipt = ContinueWatchingRemovalReceipt(item: item, plan: plan, hiddenEntry: nil)

        do {
            // Undo brings back the last position watched to.
            if let unsent = try await reportDelivery.clearPosition(of: item, on: serverID, through: client) {
                receipt = ContinueWatchingRemovalReceipt(item: item, plan: .init(resumeTicks: unsent, hide: plan.hide), hiddenEntry: nil)
            }
        } catch {
            logger.error("Clearing the resume position failed: \(error.localizedDescription, privacy: .public)")
            // A movie has nothing else to do: report it and put it back.
            guard plan.hide != nil else {
                removalNotice = .failed(item)
                await reloadContinueWatching(using: client)
                return nil
            }
            // Nothing was cleared, so Undo has no position to restore.
            receipt = ContinueWatchingRemovalReceipt(item: item, plan: .init(resumeTicks: nil, hide: plan.hide), hiddenEntry: nil)
        }

        if let hide = plan.hide, let scope = await ContinueWatchingHideStore.scope(for: client) {
            // Any failure other than "no such endpoint" still hides it here:
            // what the user asked for holds on this device either way.
            let onServer = (try? await client.hideFromContinueWatching(episodeId: hide.episodeId)) ?? false
            let entry = HiddenContinueWatchingEntry(
                seriesId: hide.seriesId,
                episodeId: hide.episodeId,
                hiddenAt: now(),
                isOnServer: onServer
            )
            hideStore.add(entry, scope: scope)
            receipt.hiddenEntry = entry
        }

        removalNotice = .removed(receipt)
        await reloadContinueWatching(using: client)
        return receipt
    }

    /// Put a removed item back: its resume position and its series.
    func undoRemoval(_ receipt: ContinueWatchingRemovalReceipt) async {
        let client = self.client
        if removalNotice?.receipt == receipt { removalNotice = nil }
        var restored = true
        if let entry = receipt.hiddenEntry, let scope = await ContinueWatchingHideStore.scope(for: client) {
            hideStore.remove(episodeId: entry.episodeId, scope: scope)
            if entry.isOnServer {
                do {
                    try await client.unhideFromContinueWatching(episodeId: entry.episodeId)
                } catch {
                    logger.error("Restoring a hidden Continue Watching item failed: \(error.localizedDescription, privacy: .public)")
                    restored = false
                }
            }
        }
        if let ticks = receipt.plan.resumeTicks {
            do {
                try await client.setPlaybackPosition(itemId: receipt.item.id, ticks: ticks)
            } catch {
                logger.error("Restoring the resume position failed: \(error.localizedDescription, privacy: .public)")
                restored = false
            }
        }
        if !restored { removalNotice = .undoFailed(receipt.item) }
        await reloadContinueWatching(using: client)
    }

    /// Just the row, not the whole of Home.
    private func reloadContinueWatching(using client: any MediaLibraryClient) async {
        guard let row = try? await loadContinueWatching(using: client) else { return }
        continueWatchingItems = row
        #if os(tvOS)
        saveContinueWatchingForTopShelf(using: client)
        #endif
        await loadContinueWatchingLibraryNames(using: client)
        await refreshSnapshot(using: client)
    }
}
