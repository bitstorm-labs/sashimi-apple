import Foundation

/// The server's libraries for the iPhone's Libraries tab and the iPad/Mac
/// side menu. A failed load used to be swallowed: an unreachable server (the
/// network itself up) showed no libraries and no way to ask again.
@MainActor
final class LibraryViewsModel: ObservableObject {
    @Published private(set) var libraries: [JellyfinLibrary] = []
    /// The last load failed. What loaded before stays listed.
    @Published private(set) var loadFailed = false

    func load(using fetch: () async throws -> [JellyfinLibrary]) async {
        do {
            libraries = try await fetch()
            loadFailed = false
        } catch is CancellationError {
            // The screen went away; nothing failed.
        } catch {
            loadFailed = true
        }
    }

    func load() async {
        await load { try await SessionManager.shared.currentClient.getLibraryViews() }
    }
}
