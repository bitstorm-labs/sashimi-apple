import Foundation

/// The play `getPlaybackInfo` set up: its session, item and the transcoder's
/// decision, for the player's stream info chip.
struct PlexCurrentPlay: Sendable {
    let playSessionId: String
    let itemId: String
    /// Whether the player was handed the file itself (no transcoder URL).
    let directPlay: Bool
    let decision: PlexDecision
}

/// The player's stream info chip (#955): `getOwnSession` describes the
/// current play in Jellyfin's session shape, which `PlayerViewModel`
/// already reads.
extension PlexClient {
    /// The current play as a Jellyfin session: from the server's live
    /// `/status/sessions` entry when this token may read it (server admins),
    /// else from the decision `getPlaybackInfo` received. Nil when nothing
    /// plays. Never throws: the chip is optional.
    func getOwnSession() async throws -> SessionInfoDto? {
        guard let play = currentPlay else { return nil }
        let live = await liveSession(for: play)
        // The play may have stopped or been replaced while the live view loaded.
        guard currentPlay?.playSessionId == play.playSessionId else { return nil }
        return live ?? Self.session(fromDecision: play)
    }

    /// Forgets the current play if it is `playSessionId`'s. A stop for an
    /// older session (the outgoing one of a rebuild, a queued stopped
    /// report) leaves the newer play alone.
    func endCurrentPlay(_ playSessionId: String) {
        if currentPlay?.playSessionId == playSessionId { currentPlay = nil }
    }

    /// Our entry in `/status/sessions`, or nil when it can't be read (a
    /// shared user's token is refused, the network failed) or holds no entry
    /// for this play. Sent without `perform`: a refusal here is not a
    /// sign-in failure and must not tell `onFailure`.
    private func liveSession(for play: PlexCurrentPlay) async -> SessionInfoDto? {
        let path = "/status/sessions"
        guard let url = url(path) else { return nil }
        let answer: (Data, HTTPURLResponse)
        do {
            answer = try await PlexHTTP.response(for: authorizedRequest(url), session: session)
        } catch {
            logger.debug("Plex \(path, privacy: .public) unavailable; using the playback decision")
            return nil
        }
        guard (200..<300).contains(answer.1.statusCode),
              let sessions = try? JSONDecoder().decode(PlexResponse<PlexSessions>.self, from: answer.0).mediaContainer
        else {
            logger.debug("Plex \(path, privacy: .public) answered \(answer.1.statusCode); using the playback decision")
            return nil
        }
        let entries = sessions.metadata ?? []
        let clientIdentifier = PlexClientIdentity.identifier(defaults: defaults)
        // Our session identifier first (the transcoder's key, or the
        // session id); else this device playing this title (a direct play
        // has no transcode session).
        let entry = entries.first { entry in
            entry.transcodeSession?.key?.split(separator: "/").last.map(String.init) == play.playSessionId
                || entry.sessionId == play.playSessionId
        } ?? entries.first { entry in
            entry.playerMachineIdentifier == clientIdentifier && entry.ratingKey == play.itemId
        }
        return entry.map { Self.session(fromLive: $0, itemId: play.itemId) }
    }

    static func session(fromLive entry: PlexSessionEntry, itemId: String) -> SessionInfoDto {
        guard let transcode = entry.transcodeSession else { return directPlaySession(itemId) }
        let video = transcode.videoDecision?.lowercased()
        let audio = transcode.audioDecision?.lowercased()
        let videoDirect = video == nil || video == "directplay" || video == "copy"
        if video == nil || video == "directplay", audio == nil || audio == "directplay" {
            return directPlaySession(itemId)
        }
        let media = entry.media?.first
        return transcodeSession(itemId, SessionTranscodingInfo(
            videoCodec: transcode.videoCodec,
            audioCodec: transcode.audioCodec,
            bitrate: media?.bitrate.map { $0 * 1000 },
            width: transcode.width ?? media?.width,
            height: transcode.height ?? media?.height,
            isVideoDirect: videoDirect,
            isAudioDirect: audio == "directplay" || audio == "copy",
            transcodeReasons: nil,
            audioChannels: transcode.audioChannels
        ))
    }

    /// Plex's decision text ("Direct play not available; Conversion OK.")
    /// names no reason the chip could show, so none is given.
    static func session(fromDecision play: PlexCurrentPlay) -> SessionInfoDto {
        if play.directPlay { return directPlaySession(play.itemId) }
        let media = play.decision.metadata?.first?.media?.first
        let part = media?.parts?.first
        let streams = part?.streams ?? []
        let video = (streams.first { $0.streamType == 1 }?.decision ?? part?.decision)?.lowercased()
        let audio = (streams.first { $0.streamType == 2 }?.decision ?? part?.decision)?.lowercased()
        let videoDirect = video == "directplay" || video == "copy"
        return transcodeSession(play.itemId, SessionTranscodingInfo(
            videoCodec: media?.videoCodec,
            audioCodec: media?.audioCodec,
            bitrate: media?.bitrate.map { $0 * 1000 },
            width: media?.width,
            height: media?.height,
            isVideoDirect: videoDirect,
            isAudioDirect: audio == "directplay" || audio == "copy",
            transcodeReasons: nil,
            audioChannels: streams.first { $0.streamType == 2 }?.channels
        ))
    }

    private static func directPlaySession(_ itemId: String) -> SessionInfoDto {
        SessionInfoDto(
            deviceId: nil, playState: SessionPlayState(playMethod: "DirectPlay"),
            transcodingInfo: nil, nowPlayingItemId: NowPlayingItemRef(id: itemId)
        )
    }

    private static func transcodeSession(_ itemId: String, _ info: SessionTranscodingInfo) -> SessionInfoDto {
        SessionInfoDto(
            deviceId: nil, playState: SessionPlayState(playMethod: "Transcode"),
            transcodingInfo: info, nowPlayingItemId: NowPlayingItemRef(id: itemId)
        )
    }
}
