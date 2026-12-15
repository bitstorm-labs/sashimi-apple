import Foundation

struct SashimiMediaReindexPlan: Equatable, Sendable {
    let entities: [SashimiMediaEntity]
    let staleIDs: [SashimiMediaEntity.ID]
}

extension SashimiMediaEntityQuery {
    /// What Spotlight should hold for these indexed ids (#411): the ones that
    /// still resolve, and the ones that are gone for good: a malformed id, a
    /// server that is no longer saved, or an item its server says was deleted.
    /// An item on a server that didn't answer is in neither list, so an outage
    /// never removes it.
    func reindexPlan(for identifiers: [SashimiMediaEntity.ID]) async throws -> SashimiMediaReindexPlan {
        await SessionManager.shared.restoreSessionForIntent()
        var entities: [SashimiMediaEntity] = []
        var staleIDs: [SashimiMediaEntity.ID] = []
        for rawIdentifier in identifiers {
            try Task.checkCancellation()
            guard let identifier = SashimiMediaEntityIdentifier(rawValue: rawIdentifier) else {
                staleIDs.append(rawIdentifier)
                continue
            }
            do {
                if let entity = try await entityResolver(identifier) {
                    entities.append(entity)
                } else {
                    staleIDs.append(rawIdentifier)
                }
            } catch SashimiMediaEntityQueryError.itemDeleted {
                staleIDs.append(rawIdentifier)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Unreachable server or no session right now: leave it be.
            }
        }
        return SashimiMediaReindexPlan(entities: entities, staleIDs: staleIDs)
    }
}
