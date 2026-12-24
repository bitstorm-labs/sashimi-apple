import Foundation

/// "Mark as Watched" and "Mark as Unwatched" are the user's last word: what
/// was watched before that and still waits to be sent must not undo it (#1181).
extension PlaybackReportDelivery {
    /// Marks the item on its server, then drops what still waits for it. If
    /// the server doesn't take the mark, everything stays as it was.
    /// - Parameters:
    ///   - hasEpisodes: a season or series, whose mark counts for each of its episodes.
    ///   - serverID: nil for the active server.
    func mark(
        _ itemID: String, played: Bool, hasEpisodes: Bool, on serverID: String?, through client: any PlayedStateMarking
    ) async throws {
        func send() async throws {
            if played { try await client.markPlayed(itemId: itemID) } else { try await client.markUnplayed(itemId: itemID) }
        }
        guard let id = serverID ?? sessionManager.activeServerId,
              let server = sessionManager.servers.first(where: { $0.id == id }) else { return try await send() }
        sessionManager.offlinePositions?.queueNotedPositions()
        store.claimReports(ofServer: id, for: server.userId)
        var titles = [itemID]
        if hasEpisodes {
            titles += await waitingEpisodes(of: itemID, on: server, through: client)
        }
        // Always in the same order, so that two marks can't wait for each other.
        let lines = titles.sorted().map { PlaybackReportLine(serverID: id, userID: server.userId, itemID: $0) }
        try await holding(lines[...]) {
            await self.liveEnds(in: lines)
            let waiting = self.store.reports.filter { lines.contains($0.line) }
            try await send()
            // One made meanwhile is from after the mark.
            for report in waiting { self.forget(report) }
        }
    }

    /// The titles something waits for that belong to this season or series. A
    /// report names only its title, so the server is asked.
    private func waitingEpisodes(of container: String, on server: ServerConfig, through client: any PlayedStateMarking) async -> [String] {
        guard let library = client as? any MediaLibraryClient else { return [] }
        var episodes: [String] = []
        let waiting = store.lines.filter { $0.serverID == server.id && $0.userID == server.userId && $0.itemID != container }
        for title in waiting.map(\.itemID) {
            do {
                let item = try await library.getItem(itemId: title)
                if item.seasonId == container || item.seriesId == container { episodes.append(title) }
            } catch where Self.isAnswer(error) {
                continue
            } catch {
                // The mark will not get through either.
                break
            }
        }
        return episodes
    }
}

extension BaseItemDto {
    /// A watched mark on it is one on each of its episodes.
    var hasEpisodes: Bool { type == .series || type == .season }
}
