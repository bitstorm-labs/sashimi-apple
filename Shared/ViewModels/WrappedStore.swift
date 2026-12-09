import Foundation
import OSLog

private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "Wrapped")

/// The signed-in user's Sashimi Wrapped, shared by the Home banner, the
/// Settings entry and the story.
@MainActor
final class WrappedStore: ObservableObject {
    static let shared = WrappedStore()

    @Published private(set) var wrapped: Wrapped?
    @Published var isStoryPresented = false
    /// Bumped by each banner dismissal, so views re-read `showsBanner`.
    @Published private(set) var dismissalVersion = 0

    private let service: WrappedService
    private let dismissals: WrappedDismissals
    private let timeZone: () -> TimeZone
    private var loadedScope: Scope?
    /// Bumped by each load and by `reset()`; only the newest load may land.
    private var refreshGeneration = 0

    init(
        service: WrappedService = WrappedService(),
        dismissals: WrappedDismissals = WrappedDismissals(),
        timeZone: @escaping () -> TimeZone = { .current }
    ) {
        self.service = service
        self.dismissals = dismissals
        self.timeZone = timeZone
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

    /// The Home banner: the entry rule, unless dismissed for this year here.
    var showsBanner: Bool { WrappedPolicy.showsBanner(wrapped, dismissals: dismissals) }

    /// Forgets the last session's year and closes its story. Anything still
    /// on its way belongs to that session and is dropped.
    func reset() {
        refreshGeneration += 1
        wrapped = nil
        isStoryPresented = false
        loadedScope = nil
    }

    /// Loads the year for whoever is signed in now. Another user or server
    /// first loses the last one's year and story. Any failure hides Wrapped.
    func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        let scope = await currentScope()
        guard generation == refreshGeneration else { return }
        if scope != loadedScope {
            wrapped = nil
            isStoryPresented = false
            loadedScope = scope
        }
        let loaded: Wrapped?
        do {
            loaded = try await service.load(timeZone: timeZone().identifier)
        } catch {
            // No user, server or response detail: just that it failed.
            logger.error("Wrapped load failed; hiding it")
            loaded = nil
        }
        // Checked after the scope's own await: a reset or newer load may land there.
        guard await currentScope() == scope, generation == refreshGeneration else { return }
        wrapped = loaded
        if !showsEntry { isStoryPresented = false }
    }

    func dismissBanner() {
        guard let wrapped else { return }
        dismissals.dismiss(year: wrapped.year)
        dismissalVersion += 1
    }

    func openStory() {
        guard showsEntry else { return }
        isStoryPresented = true
    }
}
