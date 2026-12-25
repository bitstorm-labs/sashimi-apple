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
        func send(_ client: any PlayedStateMarking) async throws {
            if played { try await client.markPlayed(itemId: itemID) } else { try await client.markUnplayed(itemId: itemID) }
        }
        guard let id = serverID ?? sessionManager.activeServerId,
              let server = sessionManager.servers.first(where: { $0.id == id }) else { return try await send(client) }
        // A switch while this waits points the app's own client at another
        // server or user: the mark is this one's.
        let client = client is JellyfinClient ? sessionManager.makeClient(for: id) ?? client : client
        sessionManager.offlinePositions?.queueNotedPositions()
        store.claimReports(ofServer: id, for: server.userId)
        var titles = [itemID]
        var undecided: [String] = []
        if hasEpisodes {
            let waiting = await waitingEpisodes(of: itemID, on: server, through: client)
            titles += waiting.found + waiting.undecided
            undecided = waiting.undecided
        }
        // Always in the same order, so that two marks can't wait for each other.
        let lines = titles.sorted().map { PlaybackReportLine(serverID: id, userID: server.userId, itemID: $0) }
        try await holding(lines[...]) {
            await self.liveEnds(in: lines)
            let waiting = self.store.reports.filter { lines.contains($0.line) }
            try await send(client)
            // One made meanwhile is from after the mark.
            for report in waiting {
                if undecided.contains(report.itemID) { self.store.noteMark(on: itemID, for: report) } else { self.forget(report) }
            }
        }
    }

    /// The titles something waits for that belong to this season or series,
    /// and those the server didn't say it of. A report names only its title,
    /// so the server is asked.
    private func waitingEpisodes(
        of container: String, on server: ServerConfig, through client: any PlayedStateMarking
    ) async -> (found: [String], undecided: [String]) {
        var titles = store.lines
            .filter { $0.serverID == server.id && $0.userID == server.userId && $0.itemID != container }
            .map(\.itemID)[...]
        guard let library = client as? any MediaLibraryClient else { return ([], Array(titles)) }
        var found: [String] = []
        var undecided: [String] = []
        while let title = titles.popFirst() {
            do {
                let item = try await library.getItem(itemId: title)
                if item.seasonId == container || item.seriesId == container { found.append(title) }
            } catch where Self.isGone(error) {
                continue
            } catch {
                undecided.append(title)
                // Each of the others could take as long to fail.
                if !Self.isAnswer(error) { break }
            }
        }
        return (found, undecided + titles)
    }

    /// Settles the marks on a season or series made while the server didn't
    /// say whether this title belongs to it (`undecidedMarks`).
    func settleMarks(in line: PlaybackReportLine, state: ServerPlayState) {
        for report in store.reports where report.line == line {
            guard let marks = report.undecidedMarks else { continue }
            if marks.contains(where: { $0 == state.seriesID || $0 == state.seasonID }) {
                forget(report)
            } else {
                store.update(id: report.id) { $0.undecidedMarks = nil }
            }
        }
    }
}

extension BaseItemDto {
    /// A watched mark on it is one on each of its episodes.
    var hasEpisodes: Bool { type == .series || type == .season }
}
