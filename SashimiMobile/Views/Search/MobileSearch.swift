import Foundation

/// Which servers the Search tab covers: the active Plex server alone, through
/// its own client (cross-server search is Jellyfin-only), or every saved
/// Jellyfin server.
enum MobileSearch {
    struct Outcome {
        let results: [ServerMediaResult]
        /// Why the results may be missing some titles; nil when all answered.
        let warning: String?
    }

    @MainActor
    static func run(query: String, session: SessionManager = .shared) async -> Outcome {
        if let server = session.activeServer, server.kind == .plex {
            let outcome = await ActiveServerSearch.search(query: query, session: session)
            return Outcome(
                results: outcome.results,
                warning: outcome.failed ? String(localized: "Couldn't reach \(server.displayName). Try again.") : nil
            )
        }
        let search = await MultiServerSearchService.searchWithStatus(query: query, limit: 50)
        return Outcome(
            results: search.results,
            warning: search.hasServerFailures
                ? String(localized: "Some saved servers could not be reached. Results may be incomplete.")
                : nil
        )
    }
}
