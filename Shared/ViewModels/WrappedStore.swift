import Foundation
import OSLog

private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "Wrapped")

/// The signed-in user's Sashimi Wrapped, shared by the Home row, the
/// Settings entry and the story.
@MainActor
final class WrappedStore: ObservableObject {
    static let shared = WrappedStore()

    /// How long an answer stays fresh enough to skip a refetch on returning
    /// to the app.
    static let returnRefreshInterval: TimeInterval = 15 * 60

    @Published private(set) var wrapped: Wrapped?
    @Published var isStoryPresented = false {
        didSet {
            // The story closed: the answer that waited for it lands now.
            guard !isStoryPresented, let held = heldAnswer else { return }
            heldAnswer = nil
            wrapped = held.wrapped
        }
    }
    /// Bumped each time the Home row is hidden, so views re-read `showsHomeRow`.
    @Published private(set) var dismissalVersion = 0
    /// The earlier year the story plays, or nil for this year's `wrapped`.
    /// Left as it was when the story closes, so its content holds still
    /// while the cover animates away.
    @Published private(set) var storyYear: Int?
    /// Earlier years fetched this session for `loadedScope`.
    @Published private(set) var pastYears: [Int: Wrapped] = [:]

    private let service: WrappedService
    private let dismissals: WrappedDismissals
    private let timeZone: () -> TimeZone
    private let now: () -> Date
    /// The active server's capabilities: no Wrapped on Plex.
    private let capabilities: @MainActor () -> ServerCapabilities
    private var loadedScope: Scope?
    /// When the last answer (a year, a 404, a closed window) landed for
    /// `loadedScope`. A failed load leaves it alone.
    private var lastLandedAt: Date?
    /// An answer that came while the story was open, so the story's year is
    /// never swapped under it. Applied when the story closes.
    private var heldAnswer: HeldAnswer?
    /// Bumped by each load and by `reset()`; only the newest load may land.
    private var refreshGeneration = 0
    /// Bumped whenever the scope's state is forgotten (`reset()` or another
    /// user or server), so an earlier year fetched before it is dropped.
    private var scopeGeneration = 0
    /// Bumped by each open; a past year that lands after a newer open never
    /// takes over the story.
    private var openGeneration = 0

    private struct HeldAnswer {
        let wrapped: Wrapped?
    }

    init(
        service: WrappedService = WrappedService(),
        dismissals: WrappedDismissals = WrappedDismissals(),
        timeZone: @escaping () -> TimeZone = { .current },
        now: @escaping () -> Date = Date.init,
        capabilities: @escaping @MainActor () -> ServerCapabilities = { SessionManager.shared.activeCapabilities }
    ) {
        self.capabilities = capabilities
        self.service = service
        self.dismissals = dismissals
        self.timeZone = timeZone
        self.now = now
    }

    /// Which user on which server a call was made for. An answer that comes
    /// back for another scope belongs to nobody and is dropped.
    private struct Scope: Equatable {
        let userId: String?
        let server: URL?
    }

    private func currentScope() async -> Scope {
        Scope(userId: await service.client.currentUserId, server: await service.client.currentServerURL)
    }

    /// The Settings entry and the story: an open window and an eligible viewer.
    var showsEntry: Bool { WrappedPolicy.showsEntry(wrapped) }

    /// Home's Wrapped row: the entry rule, unless hidden for this year here.
    var showsHomeRow: Bool { WrappedPolicy.showsHomeRow(wrapped, dismissals: dismissals) }

    /// The Wrapped the story plays: an earlier year opened from its card,
    /// else this year's.
    var storyWrapped: Wrapped? {
        guard let storyYear else { return wrapped }
        return pastYears[storyYear]
    }

    /// Forgets the last session's year, any held answer, and closes its story.
    /// Anything still on its way belongs to that session and is dropped.
    func reset() {
        refreshGeneration += 1
        forgetScope(nil)
    }

    /// Another user or server: nothing of the last one stays, the open story
    /// included. The held answer goes first so closing the story can't apply it.
    private func forgetScope(_ scope: Scope?) {
        scopeGeneration += 1
        heldAnswer = nil
        isStoryPresented = false
        wrapped = nil
        storyYear = nil
        pastYears = [:]
        lastLandedAt = nil
        loadedScope = scope
    }

    /// Loads the year for whoever is signed in now. Another user or server
    /// first loses the last one's year and story. A failed load keeps a year
    /// that already landed for this scope (a blip is not "no Wrapped"); a real
    /// 404, closed or ineligible answer still hides it.
    /// A server without Wrapped (Plex): nothing shows, with no request and no
    /// failure logged; anything still on its way is dropped.
    func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        guard capabilities().wrapped else {
            forgetScope(nil)
            return
        }
        let scope = await currentScope()
        guard generation == refreshGeneration else { return }
        if scope != loadedScope { forgetScope(scope) }
        let loaded: Wrapped?
        do {
            loaded = try await service.load(timeZone: timeZone().identifier)
        } catch {
            // No user, server or response detail: just that it failed.
            logger.error("Wrapped load failed; keeping what was there")
            return
        }
        // Checked after the scope's own await: a reset or newer load may land there.
        guard await currentScope() == scope, generation == refreshGeneration else { return }
        lastLandedAt = now()
        if isStoryPresented {
            heldAnswer = HeldAnswer(wrapped: loaded)
        } else {
            wrapped = loaded
        }
    }

    /// Returning to the app: refetches unless this user's answer on this
    /// server landed within `returnRefreshInterval`.
    func refreshOnReturn() async {
        guard capabilities().wrapped else { return }
        let scope = await currentScope()
        if scope == loadedScope, let landed = lastLandedAt,
           now().timeIntervalSince(landed) < Self.returnRefreshInterval {
            return
        }
        await refresh()
    }

    func hideHomeRow() {
        guard let wrapped else { return }
        dismissals.dismiss(year: wrapped.year)
        dismissalVersion += 1
    }

    /// This year's story, from its Home card or Settings.
    func openStory() {
        guard showsEntry else { return }
        openGeneration += 1
        storyYear = nil
        isStoryPresented = true
    }

    /// A Home card's story. This year plays at once; an earlier year is
    /// fetched the first time (under the same scope guards as `refresh()`)
    /// and kept for the session. A failed, missing, closed or wrong-year
    /// answer opens nothing.
    func openStory(year: Int) async {
        guard showsEntry, let current = wrapped else { return }
        if year == current.year {
            openStory()
            return
        }
        openGeneration += 1
        let opening = openGeneration
        if pastYears[year] == nil {
            let generation = scopeGeneration
            let scope = await currentScope()
            guard scope == loadedScope, generation == scopeGeneration else { return }
            let loaded: Wrapped?
            do {
                loaded = try await service.load(timeZone: timeZone().identifier, year: year)
            } catch {
                logger.error("Wrapped past-year load failed")
                return
            }
            // Checked after the scope's own await, as `refresh()` does.
            guard await currentScope() == scope, generation == scopeGeneration else { return }
            guard let loaded, loaded.year == year, WrappedPolicy.showsEntry(loaded) else { return }
            pastYears[year] = loaded
        }
        // Another card or Settings opened meanwhile, or a story is up: leave it.
        guard opening == openGeneration, !isStoryPresented, showsEntry else { return }
        storyYear = year
        isStoryPresented = true
    }

    /// A deep link, App Intent or Spotlight result is about to present its own
    /// cover: the story steps aside first. Returns whether it was open, so the
    /// caller can wait for the story's dismissal before presenting.
    @discardableResult
    func closeStoryForNavigation() -> Bool {
        guard isStoryPresented else { return false }
        isStoryPresented = false
        return true
    }
}
