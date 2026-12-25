import Foundation

/// Which audio and subtitle streams a PlaybackInfo request asks the server
/// for (#590).
///
/// A Jellyfin HLS transcode or remux carries exactly one audio track, mapped
/// server-side, so the choice has to travel with the request: AVPlayer has
/// nothing to choose between afterwards. The server only honours the indexes
/// when `MediaSourceId` names the source they belong to.
struct StreamTrackRequest: Equatable {
    /// "No subtitle stream". Sent on every request that does not ask for a
    /// burn-in: with the index absent the server falls back to the Jellyfin
    /// user's default subtitle, and when that is an image format it re-encodes
    /// the video with the subtitle burned in. Text subtitles never need an
    /// index, because the app fetches them as VTT and draws them itself.
    static let noSubtitle = -1

    var mediaSourceId: String
    /// Nil leaves the choice to the server (the user's server-side default).
    var audioStreamIndex: Int?
    var subtitleStreamIndex: Int = StreamTrackRequest.noSubtitle
    /// The viewer turned an in-stream subtitle off, so a server that stores
    /// track picks (Plex) is told "no subtitle". Without it, a request naming
    /// no subtitle leaves the server's stored subtitle pick alone.
    var clearsStoredSubtitle = false
    /// The audio index came from the Settings language, not a pick the
    /// viewer made. A server that stores picks per account (Plex) is not
    /// told: storing it would overwrite the track the viewer chose for this
    /// title in every other Plex app (#998). Jellyfin takes the index per
    /// request either way.
    var audioFromPreference = false
    /// The stream is for an AirPlay receiver. The subtitle is burned in, and
    /// the safe one has a profile of its own.
    var receiver: ReceiverStream?

    /// Whether the server is being asked to put a subtitle into the stream:
    /// burned into the picture, or (Plex) a segmented WebVTT rendition.
    var carriesSubtitleInStream: Bool { subtitleStreamIndex >= 0 }
}

extension PlaybackSelection {
    /// The viewer's audio pick, described by content (indexes are not stable
    /// across sources).
    struct AudioIntent: Equatable {
        let language: String?
        let displayName: String
    }

    /// The viewer's subtitle pick, described by content.
    struct SubtitleIntent: Equatable {
        let language: String?
        let displayTitle: String?
        let isExternal: Bool
    }

    /// Image-based subtitle formats (PGS, VobSub, DVB): they have no text
    /// form, so the server cannot serve them as VTT and the only way to show
    /// one is to burn it into the video. Mirrors Jellyfin's
    /// `MediaStream.IsTextFormat`; the server reports codecs in either case
    /// ("PGSSUB").
    static func isImageSubtitle(codec: String?) -> Bool {
        let codec = (codec ?? "").lowercased()
        if codec.contains("microdvd") { return false }
        return codec.contains("pgs") || codec.contains("dvd") || codec.contains("dvbsub")
            || codec == "sub" || codec == "sup" || codec == "dvb_subtitle" || codec == "xsub"
    }

    static func isImageSubtitle(_ stream: MediaStream) -> Bool {
        isImageSubtitle(codec: stream.codec)
    }

    /// The audio stream to request: the session's pick (exact name, then
    /// language), else the Settings language. Nil when nothing matches, so the
    /// server's default stands.
    ///
    /// When several streams share the wanted language (a main mix and a
    /// commentary), the one flagged default wins over the first.
    static func audioStreamIndex(
        in streams: [MediaStream],
        session: AudioIntent?,
        preferredLanguage: String
    ) -> Int? {
        let audio = streams.filter { $0.type == "Audio" && $0.index != nil }
        if let session {
            if let exact = audio.first(where: { audioDisplayName(for: $0) == session.displayName }) {
                return exact.index
            }
            if let match = firstAudioStream(in: audio, language: session.language) {
                return match.index
            }
        }
        guard !preferredLanguage.isEmpty else { return nil }
        return firstAudioStream(in: audio, language: preferredLanguage)?.index
    }

    /// A commentary or audio-description track is never the one to start
    /// on by language alone: a file that lists it first, with no default
    /// flag on the main mix, otherwise played the commentary. It is still
    /// taken when it is the only stream in the language.
    private static func firstAudioStream(in audio: [MediaStream], language: String?) -> MediaStream? {
        let matches = audio.filter { languagesMatch($0.language, language) }
        let main = matches.filter { !isCommentaryOrDescriptive($0) }
        let pool = main.isEmpty ? matches : main
        return pool.first { $0.isDefault == true } ?? pool.first
    }

    static func isCommentaryOrDescriptive(_ stream: MediaStream) -> Bool {
        let text = [stream.title, stream.displayTitle].compactMap { $0 }.joined(separator: " ").lowercased()
        return ["commentary", "descriptive", "audio description"].contains { text.contains($0) }
    }

    /// The name an audio stream carries in the player's Audio menu.
    static func audioDisplayName(for stream: MediaStream) -> String {
        if let title = stream.displayTitle, !title.isEmpty { return title }
        if let language = stream.language, !language.isEmpty {
            return Locale.current.localizedString(forLanguageCode: language) ?? language.uppercased()
        }
        return String(localized: "Track \(stream.index ?? 0)")
    }

    /// The subtitle index to request: the image stream the session asked for,
    /// otherwise `noSubtitle`. Only an explicit pick this session burns in; the
    /// Settings preference never does (see `preferredSubtitleStream`), because
    /// a burn-in is a full video re-encode.
    /// `burnsIn` says which streams only a burn-in can show: image formats
    /// on Jellyfin (the default); on Plex also styled ASS/SSA
    /// (`PlexClient.burnsIn`).
    static func burnInSubtitleIndex(
        in streams: [MediaStream],
        session: SubtitleIntent?,
        burnsIn: (MediaStream) -> Bool = isImageSubtitle
    ) -> Int {
        guard let session,
              let match = matchingSubtitleStream(
                in: streams.filter { $0.type == "Subtitle" },
                language: session.language,
                displayTitle: session.displayTitle,
                isExternal: session.isExternal
              ),
              burnsIn(match),
              let index = match.index else { return StreamTrackRequest.noSubtitle }
        return index
    }

    /// Everything the request needs to say about tracks, resolved against the
    /// streams of the source that will play.
    static func streamTrackRequest(
        mediaSourceId: String,
        streams: [MediaStream],
        audio: AudioIntent?,
        preferredAudioLanguage: String,
        subtitle: SubtitleIntent?,
        burnsIn: (MediaStream) -> Bool = isImageSubtitle
    ) -> StreamTrackRequest {
        let audioIndex = audioStreamIndex(in: streams, session: audio, preferredLanguage: preferredAudioLanguage)
        // Only the session's pick, resolved without the Settings fallback.
        let picked = audioStreamIndex(in: streams, session: audio, preferredLanguage: "")
        return StreamTrackRequest(
            mediaSourceId: mediaSourceId,
            audioStreamIndex: audioIndex,
            subtitleStreamIndex: burnInSubtitleIndex(in: streams, session: subtitle, burnsIn: burnsIn),
            audioFromPreference: audioIndex != nil && picked == nil
        )
    }

    /// Whether the PlaybackInfo response shows the request has to be made
    /// again: it named a different source (Jellyfin ignores both indexes
    /// unless `MediaSourceId` matches), the source's own streams resolve the
    /// subtitle differently, or they resolve an audio stream that is neither
    /// the one sent nor the one the server picked.
    ///
    /// `sourceIdentifiesStreams: false` (Plex): stream ids are the server's
    /// own and don't depend on the source id sent, which is the item id on
    /// the first request and the part id in the response. That difference
    /// alone used to send every Plex track pick's PUT and decision twice.
    static func needsTrackRetry(
        sent: StreamTrackRequest,
        resolved: StreamTrackRequest,
        serverAudioStreamIndex: Int?,
        sourceIdentifiesStreams: Bool = true
    ) -> Bool {
        if (sourceIdentifiesStreams && sent.mediaSourceId != resolved.mediaSourceId)
            || sent.subtitleStreamIndex != resolved.subtitleStreamIndex { return true }
        guard let wanted = resolved.audioStreamIndex, wanted != sent.audioStreamIndex else { return false }
        return wanted != serverAudioStreamIndex
    }
}

extension PlaybackSelection {
    /// One option of an HLS stream's legible group, as the selection needs it.
    struct LegibleCandidate: Equatable {
        let language: String?
        let isForcedOnly: Bool
    }

    /// Which legible option shows a subtitle the stream itself carries
    /// (Plex's segmented WebVTT rendition): the one in the track's language,
    /// a full track before a forced-only one; else the only full track. Nil
    /// when the stream carries none.
    static func inStreamLegibleOptionIndex(_ options: [LegibleCandidate], language: String?) -> Int? {
        let full = options.indices.filter { !options[$0].isForcedOnly }
        if let language, !language.isEmpty {
            let matching = options.indices.filter { languagesMatch(options[$0].language, language) }
            if let index = matching.first(where: { !options[$0].isForcedOnly }) ?? matching.first { return index }
        }
        return full.count == 1 ? full.first : nil
    }
}
