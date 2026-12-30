import Foundation
import os

/// One Discover row: a slider's titles so far and where its paging is.
struct SeerrDiscoverRow: Identifiable, Equatable {
    let slider: SeerrDiscoverSlider
    var items: [SeerrSearchItem]
    var page: Int
    var totalPages: Int

    var id: String { slider.id }
    var title: String { slider.title }
    var canLoadMore: Bool { slider != .recentRequests && page < totalPages }
}

/// The Discover section of the Requests page (#845), Seerr web's Discover:
/// Recent Requests, Trending, Popular and Upcoming Movies and Series, and the
/// Plex Watchlist. Rows that come back empty (a watchlist the account
/// doesn't have, say) are left out. Every poster carries Seerr's badge.
@MainActor
final class SeerrDiscoverModel: ObservableObject {
    @Published private(set) var rows: [SeerrDiscoverRow] = []
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoaded = false
    @Published var errorMessage: String?

    /// Seerr web's Recent Requests slider takes ten.
    static let recentRequestsCount = 10

    private static let logger = Logger(subsystem: "com.mondominator.sashimi", category: "SeerrDiscover")
    private let session: SeerrSession
    /// Whose rows are showing: another account never sees them.
    private var rowsClient: SeerrClient?
    private let titles = SeerrTitleCache()
    private var loadingMore: Set<SeerrDiscoverSlider> = []

    init(session: SeerrSession = .shared) {
        self.session = session
    }

    func load() async {
        guard let client = session.client else {
            rows = []
            hasLoaded = true
            return
        }
        isLoading = true
        defer {
            isLoading = false
            hasLoaded = true
        }
        let userId = session.state.user?.id
        var outcomes = await Self.firstPages(SeerrDiscoverSlider.allCases, client: client, titles: titles, userId: userId)
        guard !Task.isCancelled else { return }
        show(outcomes, from: client)
        // Seven requests at once is where a busy server drops one: ask again,
        // once, unless nothing answered at all.
        let dropped = SeerrDiscoverSlider.allCases.filter { slider in
            guard case .failure(let error)? = outcomes[slider] else { return false }
            return Self.isWorthAnotherTry(error)
        }
        if !dropped.isEmpty, dropped.count < outcomes.count {
            let again = await Self.firstPages(dropped, client: client, titles: titles, userId: userId)
            guard !Task.isCancelled else { return }
            outcomes.merge(again) { _, new in new }
            // Only these: another row may have paged on meanwhile.
            show(again, from: client)
        }
        if let error = failure(in: outcomes), rows.isEmpty || !outcomes.values.contains(where: { (try? $0.get()) != nil }) {
            await session.handle(error)
        }
    }

    /// Paging: call as each poster appears; the row's next page loads when
    /// it's among the last few.
    func loadMoreIfNeeded(_ slider: SeerrDiscoverSlider, after item: SeerrSearchItem) async {
        guard let rowIndex = rows.firstIndex(where: { $0.slider == slider }),
              rows[rowIndex].canLoadMore, !loadingMore.contains(slider),
              let index = rows[rowIndex].items.firstIndex(where: { $0.id == item.id }),
              index >= rows[rowIndex].items.count - 5,
              let client = session.client else { return }
        loadingMore.insert(slider)
        defer { loadingMore.remove(slider) }
        let next = rows[rowIndex].page + 1
        guard let page = try? await client.discover(slider, page: next) else { return }
        let items = await Self.items(for: page.results, slider: slider, client: client, titles: titles, userId: session.state.user?.id)
        guard let current = rows.firstIndex(where: { $0.slider == slider }) else { return }
        let known = Set(rows[current].items.map(\.id))
        rows[current].items += items.filter { !known.contains($0.id) }
        rows[current].page = page.page
        rows[current].totalPages = page.totalPages
    }

    // MARK: Private

    /// Puts the answers on the page. A row that failed, or wasn't asked for,
    /// keeps what it showed for this account.
    private func show(_ outcomes: [SeerrDiscoverSlider: Result<SeerrDiscoverRow, Error>], from client: SeerrClient) {
        let earlier = rowsClient === client ? rows : []
        rows = SeerrDiscoverSlider.allCases.compactMap { slider in
            switch outcomes[slider] {
            case .success(let row): return row.items.isEmpty ? nil : row
            case .failure(let error):
                Self.logger.error("Discover row \(slider.rawValue, privacy: .public) failed: \(error.localizedDescription, privacy: .private)")
                return earlier.first { $0.slider == slider }
            case nil: return earlier.first { $0.slider == slider }
            }
        }
        rowsClient = client
        errorMessage = rows.isEmpty ? failure(in: outcomes)?.localizedDescription : nil
    }

    private func failure(in outcomes: [SeerrDiscoverSlider: Result<SeerrDiscoverRow, Error>]) -> Error? {
        for slider in SeerrDiscoverSlider.allCases {
            if case .failure(let error)? = outcomes[slider], !(error is CancellationError) { return error }
        }
        return nil
    }

    private static func firstPages(
        _ sliders: [SeerrDiscoverSlider], client: SeerrClient, titles: SeerrTitleCache, userId: Int?
    ) async -> [SeerrDiscoverSlider: Result<SeerrDiscoverRow, Error>] {
        await withTaskGroup(of: (SeerrDiscoverSlider, Result<SeerrDiscoverRow, Error>).self) { group in
            for slider in sliders {
                group.addTask {
                    do {
                        return (slider, .success(try await Self.firstPage(slider, client: client, titles: titles, userId: userId)))
                    } catch {
                        return (slider, .failure(error))
                    }
                }
            }
            var outcomes: [SeerrDiscoverSlider: Result<SeerrDiscoverRow, Error>] = [:]
            for await (slider, outcome) in group { outcomes[slider] = outcome }
            return outcomes
        }
    }

    /// Not a refusal: no watchlist, or no permission, fails the same way again.
    private static func isWorthAnotherTry(_ error: Error) -> Bool {
        switch error as? SeerrError {
        case .network: return true
        case .server(let status, _): return status >= 500 || status == 429
        default: return false
        }
    }

    private static func firstPage(
        _ slider: SeerrDiscoverSlider,
        client: SeerrClient,
        titles: SeerrTitleCache,
        userId: Int?
    ) async throws -> SeerrDiscoverRow {
        if slider == .recentRequests {
            let page = try await client.requestPage(filter: .all, take: recentRequestsCount, skip: 0, requestedBy: nil)
            await titles.fill(for: page.results, client: client)
            let results = page.results.compactMap { request -> SeerrSearchResult? in
                guard let target = SeerrTitleCache.target(for: request) else { return nil }
                let known = titles.entry(for: target)
                return SeerrSearchResult(
                    tmdbId: target.tmdbId,
                    kind: target.kind,
                    title: known?.title ?? String(localized: "Unknown title"),
                    posterPath: known?.posterPath,
                    mediaInfo: request.media ?? known?.mediaInfo
                )
            }
            return SeerrDiscoverRow(slider: slider, items: unique(results, userId: userId), page: 1, totalPages: 1)
        }
        let page = try await client.discover(slider)
        let items = await items(for: page.results, slider: slider, client: client, titles: titles, userId: userId)
        return SeerrDiscoverRow(slider: slider, items: items, page: page.page, totalPages: page.totalPages)
    }

    /// The watchlist has no posters or media state: they come from each
    /// title's details, as on the website.
    private static func items(
        for results: [SeerrSearchResult],
        slider: SeerrDiscoverSlider,
        client: SeerrClient,
        titles: SeerrTitleCache,
        userId: Int?
    ) async -> [SeerrSearchItem] {
        guard slider == .watchlist else { return unique(results, userId: userId) }
        await titles.fill(results.map(SeerrTarget.init), client: client)
        let filled = results.map { result -> SeerrSearchResult in
            guard let known = titles.entry(for: SeerrTarget(result)) else { return result }
            var result = result
            if result.posterPath == nil { result.posterPath = known.posterPath }
            if result.mediaInfo == nil { result.mediaInfo = known.mediaInfo }
            if result.title.isEmpty { result.title = known.title }
            return result
        }
        return unique(filled, userId: userId)
    }

    private static func unique(_ results: [SeerrSearchResult], userId: Int?) -> [SeerrSearchItem] {
        var seen = Set<String>()
        return results.filter { seen.insert($0.id).inserted }.map {
            SeerrSearchItem(result: $0, badge: SeerrBadge(mediaInfo: $0.mediaInfo, userId: userId))
        }
    }
}

extension SeerrSearchItem {
    /// The poster's pill on Discover, in Seerr web's words: nothing for a
    /// title nobody has asked for.
    var discoverTag: SeerrStatusLabel? {
        switch result.mediaInfo?.mediaStatus {
        case .available: return SeerrStatusLabel(label: String(localized: "Available"), tone: .available)
        case .partiallyAvailable: return SeerrStatusLabel(label: String(localized: "Partially Available"), tone: .coming)
        case .processing: return SeerrStatusLabel(label: String(localized: "Processing"), tone: .coming)
        case .pending: return SeerrStatusLabel(label: String(localized: "Requested"), tone: .pending)
        case .unknown, .blocklisted, .deleted, .none:
            return badge == .declined ? SeerrStatusLabel(label: String(localized: "Declined"), tone: .declined) : nil
        }
    }
}
