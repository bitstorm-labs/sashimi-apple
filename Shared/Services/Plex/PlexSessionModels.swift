import Foundation

// `/status/sessions`, decoded leniently like PlexModels.swift.

/// The `MediaContainer` of `/status/sessions` (server admins only; a shared
/// user's token is refused).
struct PlexSessions: Decodable, Sendable {
    let metadata: [PlexSessionEntry]?

    private enum CodingKeys: String, CodingKey {
        case metadata = "Metadata"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        metadata = c.lossy(.metadata)
    }
}

/// One play in `/status/sessions`: the title, the output `Media`, the
/// `Session` and `Player` it belongs to, and a `TranscodeSession` unless it
/// is a direct play.
struct PlexSessionEntry: Decodable, Sendable {
    let ratingKey: String?
    let media: [PlexMedia]?
    let sessionId: String?
    let playerMachineIdentifier: String?
    let transcodeSession: PlexTranscodeSession?

    private enum CodingKeys: String, CodingKey {
        case ratingKey
        case media = "Media"
        case session = "Session"
        case player = "Player"
        case transcodeSession = "TranscodeSession"
    }

    private enum SessionKeys: String, CodingKey { case id }
    private enum PlayerKeys: String, CodingKey { case machineIdentifier }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ratingKey = c.lossyString(.ratingKey)
        media = c.lossy(.media)
        sessionId = (try? c.nestedContainer(keyedBy: SessionKeys.self, forKey: .session))?.lossyString(.id)
        playerMachineIdentifier = (try? c.nestedContainer(keyedBy: PlayerKeys.self, forKey: .player))?
            .lossyString(.machineIdentifier)
        transcodeSession = c.lossy(.transcodeSession)
    }
}

/// What the transcoder does for one play. `key` is
/// `/transcode/sessions/{session}`; decisions are "directplay", "copy" or
/// "transcode".
struct PlexTranscodeSession: Decodable, Sendable {
    let key: String?
    let videoDecision: String?
    let audioDecision: String?
    let videoCodec: String?
    let audioCodec: String?
    let audioChannels: Int?
    let width: Int?
    let height: Int?

    private enum CodingKeys: String, CodingKey {
        case key, videoDecision, audioDecision, videoCodec, audioCodec, audioChannels, width, height
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.lossyString(.key)
        videoDecision = c.lossyString(.videoDecision)
        audioDecision = c.lossyString(.audioDecision)
        videoCodec = c.lossyString(.videoCodec)
        audioCodec = c.lossyString(.audioCodec)
        audioChannels = c.lossyInt(.audioChannels)
        width = c.lossyInt(.width)
        height = c.lossyInt(.height)
    }
}
