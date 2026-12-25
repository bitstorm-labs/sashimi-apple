import Foundation

/// "Remove from Continue Watching" is the user's word on where a title stands:
/// a position from before that and still waiting to be sent must not bring it
/// back (#1188).
extension PlaybackReportDelivery {
    /// Clears the title's resume point on its server, then drops the positions
    /// that still wait for it. That it was watched to the end still counts. If
    /// the server doesn't clear it, everything stays as it was. Asks nothing
    /// of the server if there is no position anywhere.
    /// - Parameter serverID: the one `item` is from.
    /// - Returns: the last position dropped, unless the title was played on
    ///   another device since: then the server's own is the last one.
    func clearPosition(
        of item: BaseItemDto, on serverID: String?, through client: any MediaLibraryClient
    ) async throws -> Int64? {
        let hasPosition = (item.userData?.playbackPositionTicks ?? 0) > 0
        guard let serverID, let server = sessionManager.servers.first(where: { $0.id == serverID }) else {
            if hasPosition { try await client.setPlaybackPosition(itemId: item.id, ticks: 0) }
            return nil
        }
        // As for a mark: a switch meanwhile must not send it elsewhere.
        let client: any MediaLibraryClient = client is JellyfinClient ? sessionManager.makeClient(for: serverID) ?? client : client
        sessionManager.offlinePositions?.queueNotedPositions()
        store.claimReports(ofServer: serverID, for: server.userId)
        let line = PlaybackReportLine(serverID: serverID, userID: server.userId, itemID: item.id)
        guard hasPosition || store.reports.contains(where: { $0.line == line }) else { return nil }
        var dropped: [PendingPlaybackReport] = []
        try await holding([line]) {
            await self.liveEnds(in: [line])
            let waiting = self.store.reports.filter { $0.line == line }
            try await client.setPlaybackPosition(itemId: item.id, ticks: 0)
            // One made meanwhile is from after the removal.
            dropped = waiting.filter { !Self.isWatched($0, runTimeTicks: item.runTimeTicks) }
            dropped.forEach(self.forget)
            // Those that stay have no position to put back either. Not nil:
            // half settled, they are still to be finished as such.
            for report in waiting {
                self.store.update(id: report.id) { if $0.positionToRestore != nil { $0.positionToRestore = 0 } }
            }
        }
        let lastPlayed = DateFormatting.parseDate(item.userData?.lastPlayedDate) ?? .distantPast
        return dropped.last {
            $0.kind != .start && $0.positionTicks > 0 && !isPlayedSince($0, lastPlayed: lastPlayed)
        }?.positionTicks
    }
}
