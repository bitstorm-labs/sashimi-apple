import Foundation

/// Sashimi Wrapped as the app uses it: what to send, and what a missing route means.
struct WrappedService {
    let client: JellyfinClient

    init(client: JellyfinClient = .shared) {
        self.client = client
    }

    /// Nil on 404: no plugin, or one older than the Wrapped release. Nil
    /// `year` is the current one.
    func load(timeZone: String, year: Int? = nil) async throws -> Wrapped? {
        do {
            return try await client.getWrapped(timeZone: timeZone, year: year)
        } catch JellyfinError.httpError(let code) where code == 404 {
            return nil
        }
    }
}
