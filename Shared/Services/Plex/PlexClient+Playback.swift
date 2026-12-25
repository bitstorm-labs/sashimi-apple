import Foundation

// swiftlint:disable function_parameter_count
// getPlaybackInfo mirrors JellyfinClient's full parameter list (PlayerServerClient).

/// What a lookup said about one Plex part (one file of a media version).
struct PlexPartInfo: Sendable {
    /// `/library/parts/{id}/{changedAt}/file.{ext}`, the direct-play path.
    let key: String?
    /// The part's streams as `MediaStream`s; `index` is the Plex stream id.
    let streams: [MediaStream]
}

/// Playback on a Plex server: the universal transcoder's decision, direct
/// play, HLS transcode, subtitles and skip markers.
///
/// Subtitles (spec §4, ruling F23):
/// - External text tracks are sideloaded: `subtitleRequest` fetches
///   `/library/streams/{id}`.
/// - Embedded text tracks go out as WebVTT inside the HLS playlist
///   (`subtitles=segmented` plus a WebVTT subtitle profile), with the video
///   stream-copied where it can be. Plex can't hand out an embedded track as a
///   file (`/library/streams/{id}` answers 501 for one), so they can't be
///   sideloaded.
/// - Only image formats (PGS, VobSub, DVD/DVB) and styled ASS/SSA are burned
///   in, because Plex has no text form of them that keeps their look.
///
/// Tokens: the decision, track and stop calls send `X-Plex-Token` in a header.
/// Only the URLs handed to AVPlayer (`getPlaybackURL`, `resolveHLSStreamURL`)
/// carry it in the query, and they are never logged.
extension PlexClient {
    static let transcodePath = "/video/:/transcode/universal"

    /// The client-profile addition that lets Plex's transcoder emit an
    /// embedded text subtitle as segmented WebVTT in the HLS playlist.
    /// Checked against a real server: without it the track comes back as
    /// `unavailable`.
    static let webVTTSubtitleProfile =
        "add-transcode-target(type=subtitleProfile&context=streaming&protocol=hls&container=webvtt&subtitleCodec=webvtt)"

    /// The client-profile addition that lets a converted stream keep AC3 and
    /// E-AC3 audio. Plex follows its stock profile for `X-Plex-Platform`, and
    /// the iOS one's HLS target allows only AAC and MP3 at two channels, so on
    /// iPhone and iPad every 5.1 AC3/E-AC3 source became quiet stereo MP3
    /// (checked on a real server: `mp3 2ch transcode` without this,
    /// `eac3 6ch copy` with it). AVFoundation decodes both on every Apple
    /// platform, so it is always sent; on tvOS, whose stock target already
    /// lists them, it changes nothing.
    ///
    /// `append-transcode-target-codec`, never `add-transcode-target`: the
    /// stock profile already has a streaming HLS video target, and Plex
    /// rejects a second one ("video transcode target already exists"). No
    /// video codec is appended: appending HEVC made Plex encode to HEVC.
    static let surroundAudioProfile =
        "append-transcode-target-codec(type=videoProfile&context=streaming&protocol=hls&audioCodec=ac3,eac3)"

    /// Plex's separator between client-profile additions.
    static let profileExtraSeparator = "+"

    /// `X-Plex-Client-Profile-Extra` for one request: always the surround
    /// audio addition, plus the WebVTT subtitle one when an embedded text
    /// subtitle travels in the playlist. It rides in the decision query and
    /// in the start.m3u8 URL built from that same query, so the stream
    /// follows the profile the decision was made with.
    static func clientProfileExtra(segmentedSubtitles: Bool) -> String {
        ([surroundAudioProfile] + (segmentedSubtitles ? [webVTTSubtitleProfile] : []))
            .joined(separator: profileExtraSeparator)
    }

    /// The safe stream for an AirPlay receiver keeps to Plex's stock target,
    /// H.264 and stereo in TS segments, so it adds nothing.
    static func clientProfileQuery(segmentedSubtitles: Bool, receiver: ReceiverStream?) -> [(String, String)] {
        guard receiver != .safe else { return [] }
        return [("X-Plex-Client-Profile-Extra", clientProfileExtra(segmentedSubtitles: segmentedSubtitles))]
    }

    // MARK: - Pure helpers

    /// Plex's `videoResolution` for a Sashimi quality tier's max width.
    static func videoResolution(forMaxWidth maxWidth: Int?) -> String? {
        guard let maxWidth else { return nil }
        switch maxWidth {
        case 3840...: return "3840x2160"
        case 1920...: return "1920x1080"
        case 1280...: return "1280x720"
        default: return "854x480"
        }
    }

    /// Whether Plex must burn `stream` into the picture to show it: image
    /// formats and styled ASS/SSA. Text tracks, embedded or external, are
    /// delivered as text (ruling F23).
    static func burnsIn(_ stream: MediaStream) -> Bool {
        let codec = (stream.codec ?? "").lowercased()
        let burned: Set<String> = [
            "pgs", "pgssub", "hdmv_pgs_subtitle", "vobsub", "dvdsub", "dvd_subtitle",
            "dvbsub", "dvb_subtitle", "ass", "ssa"
        ]
        return burned.contains(codec)
    }

    /// Whether `url` reaches the server on the local network, which Plex's
    /// `location` parameter needs. Besides plain private addresses this reads
    /// the address a `*.plex.direct` name encodes (`192-168-1-4.<hash>.plex.direct`),
    /// because every Plex connection, local ones included, can use one.
    /// Sent on every decision and start request (see `getPlaybackInfo`).
    static let audioBoost = 200

    static func isLocalAddress(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return false }
        if host.hasSuffix(".plex.direct"), let label = host.split(separator: ".").first {
            let octets = label.split(separator: "-", omittingEmptySubsequences: false)
            guard octets.count == 4, octets.allSatisfy({ UInt8($0) != nil }) else { return false }
            return PlaybackSelection.isLocalServer(URL(string: "http://" + octets.joined(separator: ".")))
        }
        return PlaybackSelection.isLocalServer(url)
    }

    /// RFC 3986 unreserved characters: everything else in a query value is
    /// percent-encoded, so `path=/library/…` and the profile's `&`/`=` survive.
    private static let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    static func encodedQuery(_ items: [(String, String)]) -> String {
        items.map { name, value in
            let encodedName = name.addingPercentEncoding(withAllowedCharacters: unreserved) ?? name
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
            return encodedName + "=" + encodedValue
        }
        .joined(separator: "&")
    }

    /// `{base}{path}?{percentEncodedQuery}`.
    nonisolated private func url(_ path: String, percentEncodedQuery: String) -> URL? {
        url(path) { $0.percentEncodedQuery = percentEncodedQuery }
    }

    // MARK: - Part cache

    func cacheParts(of metadata: PlexMetadata) {
        for media in metadata.media ?? [] {
            for part in media.parts ?? [] {
                guard let id = part.id else { continue }
                partCache[String(id)] = PlexPartInfo(key: part.key, streams: (part.streams ?? []).map(PlexTranslator.stream))
            }
        }
    }

    // MARK: - Requests

    /// Sends a request with Plex's headers and returns the body and status
    /// without judging the status (the decision call reads refusals out of a
    /// 4xx body). Transport failures and 401s tell `onFailure`, as `fetch` does.
    func send(
        _ path: String, query: [(String, String)], method: String = "GET", headers extra: [String: String] = [:]
    ) async throws -> (Data, Int) {
        guard let url = url(path, percentEncodedQuery: Self.encodedQuery(query)) else { throw PlexError.decoding }
        var request = authorizedRequest(url, method: method)
        for (field, value) in extra { request.setValue(value, forHTTPHeaderField: field) }
        let (data, response) = try await perform(request, path: path)
        return (data, response.statusCode)
    }

    /// `send`, throwing on any non-2xx answer.
    func sendExpectingSuccess(
        _ path: String, query: [(String, String)], method: String = "GET", headers: [String: String] = [:]
    ) async throws {
        let (_, status) = try await send(path, query: query, method: method, headers: headers)
        guard (200..<300).contains(status) else {
            logger.error("Plex \(path, privacy: .public) answered \(status)")
            throw PlexError.httpStatus(status)
        }
    }

    // MARK: - PlayerServerClient

    func getPlaybackInfo(
        itemId: String, itemType: ItemType?, engine: PlaybackEngineKind, maxBitrate: Int?,
        maxWidth: Int?, forceDirectPlay: Bool, forceTranscode: Bool,
        allowVideoStreamCopy: Bool, allowAudioStreamCopy: Bool,
        tracks: StreamTrackRequest?
    ) async throws -> PlaybackInfoResponse {
        // Same guard as Jellyfin: a container type has nothing to play.
        if let itemType, !itemType.isPlayableMediaType {
            throw JellyfinError.nonPlayableItem(itemType)
        }

        let (metadata, _) = try await self.metadata(itemId)
        guard let chosen = Self.chooseSource(in: metadata, mediaSourceId: tracks?.mediaSourceId) else {
            throw PlexError.httpStatus(404)
        }
        let source = chosen.source

        let applied = try await appliedTracks(tracks, itemId: itemId, chosen: chosen)
        let subtitle = applied.subtitle >= 0
            ? source.mediaStreams?.first { $0.type == "Subtitle" && $0.index == applied.subtitle }
            : nil
        // An AirPlay receiver shows only the picture.
        let burn = subtitle.map { Self.burnsIn($0) || tracks?.receiver != nil } ?? false
        let embeddedText = subtitle.map { !burn && $0.isExternal != true } ?? false

        // Force Direct Play is overridden by an explicit quality pick and by a
        // subtitle that needs the transcoder.
        let force = forceDirectPlay && !forceTranscode && !burn && !embeddedText
        // Auto (no explicit cap) asks for the measured bandwidth, as on
        // Jellyfin. An explicit pick is sent as it is.
        let cap = maxBitrate ?? autoCapForRequest()
        // A source of unknown bitrate fits Auto (Plex decides), never a pick.
        let fitsCap = source.bitrate.map { $0 <= cap } ?? (maxBitrate == nil)
        let deviceCanPlay = engine.demuxesEverything || DeviceMediaCompatibility.canDirectPlayOnDevice(source)
        let askDirectPlay = force || (!forceTranscode && !burn && !embeddedText && fitsCap && deviceCanPlay)

        let playSessionId = UUID().uuidString
        var query: [(String, String)] = [
            ("path", "/library/metadata/\(itemId)"),
            ("mediaIndex", String(chosen.mediaIndex)),
            ("partIndex", String(chosen.partIndex)),
            ("protocol", "hls"),
            ("directPlay", askDirectPlay ? "1" : "0"),
            ("directStream", allowVideoStreamCopy ? "1" : "0"),
            ("directStreamAudio", allowAudioStreamCopy ? "1" : "0"),
            // audioBoost: when Plex folds 5.1 to stereo itself (a DTS/TrueHD
            // source on the stock AAC target) it limits the downmix to
            // (audioBoost-100)/10 dB; the default 100 came out about 8 dB
            // quiet. 200 keeps the level; a copied track is untouched. As Roku.
            ("fastSeek", "1"), ("audioBoost", String(Self.audioBoost)),
            ("session", playSessionId),
            ("location", Self.isLocalAddress(baseURL) ? "lan" : "wan")
        ]
        // Like Jellyfin's first Auto request, Auto sends no width: the player's
        // second pass (constrainedAutoOverride / autoReencodeOverride) adds
        // one when Plex re-encodes.
        if !force {
            query.append(("maxVideoBitrate", String(cap / 1000)))
            if let resolution = Self.videoResolution(forMaxWidth: maxWidth) { query.append(("videoResolution", resolution)) }
        }
        // The Settings-language track goes with this stream only, so the
        // transcode plays it without storing it on the viewer's account.
        query += applied.streamQuery + [("subtitles", burn ? "burn" : (embeddedText ? "segmented" : "none"))]
        query += Self.clientProfileQuery(segmentedSubtitles: embeddedText, receiver: tracks?.receiver)
        query += startURLIdentity(playSessionId: playSessionId)

        let decision = try await decide(query: query, playSessionId: playSessionId)
        let partDecision = decision.metadata?.first?.media?.first?.parts?.first?.decision
        let directPlay = askDirectPlay && partDecision == "directplay"
        currentPlay = PlexCurrentPlay(
            playSessionId: playSessionId, itemId: itemId, directPlay: directPlay, decision: decision
        )

        var result = MediaSourceInfo(
            id: source.id,
            path: nil,
            container: source.container,
            supportsDirectPlay: directPlay,
            supportsDirectStream: nil,
            supportsTranscoding: true,
            transcodingUrl: directPlay ? nil : "\(Self.transcodePath)/start.m3u8?\(Self.encodedQuery(query))",
            mediaStreams: source.mediaStreams,
            bitrate: source.bitrate,
            defaultAudioStreamIndex: applied.audio
        )
        // Only a subtitle that travels in the stream (burned or segmented);
        // an external one is sideloaded and needs nothing here.
        result.appliedSubtitleStreamIndex = (burn || embeddedText) ? applied.subtitle : StreamTrackRequest.noSubtitle
        Self.noteVideoDecision(decision, directPlay: directPlay, in: &result)
        return PlaybackInfoResponse(mediaSources: [result], playSessionId: playSessionId)
    }

    /// What the stream will carry: the request, unless the server refused to
    /// store it. Then its stored audio plays and no subtitle is put in the
    /// stream (the viewer didn't ask for the stored one), and the response
    /// says so, so the player's menus show what really plays.
    /// A Settings-language audio index is never stored (`selectTracks`): it
    /// travels in the decision and start query instead, and is what plays
    /// either way.
    private func appliedTracks(
        _ tracks: StreamTrackRequest?, itemId: String, chosen: ChosenSource
    ) async throws -> AppliedTracks {
        let storedAudio = chosen.source.defaultAudioStreamIndex
        guard let tracks else { return AppliedTracks(audio: storedAudio, subtitle: StreamTrackRequest.noSubtitle) }
        let requestAudio = tracks.audioFromPreference ? tracks.audioStreamIndex : nil
        let accepted = try await selectTracks(
            tracks, itemId: itemId, partId: chosen.source.id, currentStreams: chosen.streams
        )
        guard accepted else {
            return AppliedTracks(
                audio: requestAudio ?? storedAudio, subtitle: StreamTrackRequest.noSubtitle, requestAudio: requestAudio
            )
        }
        return AppliedTracks(
            audio: tracks.audioStreamIndex ?? storedAudio, subtitle: tracks.subtitleStreamIndex, requestAudio: requestAudio
        )
    }

    private struct AppliedTracks {
        let audio: Int?
        let subtitle: Int
        /// Sent with this stream only, never stored on the account.
        var requestAudio: Int?

        var streamQuery: [(String, String)] {
            requestAudio.map { [("audioStreamID", String($0))] } ?? []
        }
    }

    /// `PUT /library/parts/{id}` when the request names an audio or subtitle
    /// stream; `subtitleStreamID=0` means none, sent only when the viewer
    /// turned an in-stream subtitle off. Plex stores the pick per user.
    /// A refused pick (a shared server may answer 403) doesn't stop playback:
    /// it goes on with the server's stored tracks. A 401 or transport failure
    /// still throws. In debug builds the part's current picks are journaled
    /// first, and the PUT is not sent if they can't be.
    /// - Returns: false when the server refused the pick.
    private func selectTracks(
        _ tracks: StreamTrackRequest, itemId: String, partId: String, currentStreams: [PlexStream]
    ) async throws -> Bool {
        let subtitleChoice: Int? = tracks.subtitleStreamIndex >= 0
            ? tracks.subtitleStreamIndex
            : (tracks.clearsStoredSubtitle ? 0 : nil)
        // Plex stores the pick on the viewer's account, for every Plex app:
        // only a track the viewer chose goes there, never one this app
        // derived from its own language setting.
        let audioChoice = tracks.audioFromPreference ? nil : tracks.audioStreamIndex
        guard audioChoice != nil || subtitleChoice != nil else { return true }
        try await journalBeforeTrackPick(itemId: itemId, partId: partId, streams: currentStreams)
        var query: [(String, String)] = []
        if let audio = audioChoice { query.append(("audioStreamID", String(audio))) }
        // Only a subtitle choice is stored: an audio-only pick leaves the
        // viewer's stored subtitle alone (0 = an explicit "none").
        if let subtitleChoice { query.append(("subtitleStreamID", String(subtitleChoice))) }
        let path = "/library/parts/\(partId)"
        let (_, status) = try await send(path, query: query, method: "PUT")
        guard (200..<300).contains(status) else {
            logger.error("Plex \(path, privacy: .public) answered \(status); playing the stored tracks")
            return false
        }
        return true
    }

    /// AVPlayer can't send headers, so the start URL names the device and the
    /// session itself (a real server answers 400 without them). None of these
    /// is a credential.
    private func startURLIdentity(playSessionId: String) -> [(String, String)] {
        let identity = PlexHTTP.headers(token: nil, defaults: defaults)
        let fields = ["X-Plex-Client-Identifier", "X-Plex-Product", "X-Plex-Platform"]
        return fields.compactMap { field in identity[field].map { (field, $0) } }
            + [("X-Plex-Session-Identifier", playSessionId)]
    }

    private struct ChosenSource {
        let source: MediaSourceInfo
        let mediaIndex: Int
        let partIndex: Int
        /// The part's raw streams, with Plex's `selected` flags.
        let streams: [PlexStream]
    }

    /// The source `mediaSourceId` names (a part id), else the first, with its
    /// media and part positions for the decision call.
    private static func chooseSource(in metadata: PlexMetadata, mediaSourceId: String?) -> ChosenSource? {
        // `mediaSources` lists every part that has an id, in this same order.
        var positions: [(index: (media: Int, part: Int), streams: [PlexStream])] = []
        for (mediaIndex, media) in (metadata.media ?? []).enumerated() {
            for (partIndex, part) in (media.parts ?? []).enumerated() where part.id != nil {
                positions.append(((mediaIndex, partIndex), part.streams ?? []))
            }
        }
        let entries = zip(PlexTranslator.mediaSources(metadata), positions).map {
            ChosenSource(source: $0, mediaIndex: $1.index.media, partIndex: $1.index.part, streams: $1.streams)
        }
        return entries.first { $0.source.id == mediaSourceId } ?? entries.first
    }

    /// Asks the universal transcoder what it will do. A refusal (a general
    /// decision code outside 1000–1999, or a 4xx carrying Plex's text) throws
    /// `remotePlaybackRefused` with Plex's own words. Never retried: the
    /// paywall is Plex's call.
    private func decide(query: [(String, String)], playSessionId: String) async throws -> PlexDecision {
        let (data, status) = try await send(
            "\(Self.transcodePath)/decision", query: query,
            headers: ["X-Plex-Session-Identifier": playSessionId]
        )
        let decision = try? JSONDecoder().decode(PlexResponse<PlexDecision>.self, from: data).mediaContainer
        let text = decision?.generalDecisionText.flatMap { $0.isEmpty ? nil : $0 }
        guard (200..<300).contains(status) else {
            if let text, (400..<500).contains(status) { throw PlexError.remotePlaybackRefused(message: text) }
            logger.error("Plex decision answered \(status)")
            throw PlexError.httpStatus(status)
        }
        guard let decision else { throw PlexError.decoding }
        if let code = decision.generalDecisionCode, !(1000..<2000).contains(code) {
            logger.error("Plex declined playback with decision code \(code)")
            throw PlexError.remotePlaybackRefused(message: text ?? String(localized: "Plex won't play this title (decision \(code))."))
        }
        return decision
    }

    /// `{base}{transcodingPath}&X-Plex-Token=…` for AVPlayer, which can't send
    /// headers. Never logged. Jellyfin's HDR playlist workarounds don't apply.
    func resolveHLSStreamURL(transcodingPath: String) async -> JellyfinClient.HLSStreamResolution? {
        guard transcodingPath.hasPrefix("/"),
              let encodedToken = token.addingPercentEncoding(withAllowedCharacters: Self.unreserved) else { return nil }
        let parts = transcodingPath.split(separator: "?", maxSplits: 1).map(String.init)
        let existing = parts.count > 1 ? parts[1] + "&" : ""
        guard let url = url(parts[0], percentEncodedQuery: existing + "X-Plex-Token=" + encodedToken) else { return nil }
        return JellyfinClient.HLSStreamResolution(url: url, pinnedVariant: false, pinnedMultivariantPlaylist: nil)
    }

    /// `{base}{part.key}?X-Plex-Token=…` for AVPlayer, from the part key the
    /// last lookup cached; otherwise Plex's generic part path. Never logged.
    func getPlaybackURL(itemId: String, mediaSourceId: String, container: String?) async -> URL? {
        let path = partCache[mediaSourceId]?.key ?? "/library/parts/\(mediaSourceId)/0/file.\(container ?? "mkv")"
        return url(path, query: [URLQueryItem(name: "X-Plex-Token", value: token)])
    }

    /// A 404 means the transcode session is already gone, which is the
    /// goal: after a rebuild the outgoing session's stopped timeline has
    /// ended it (a real server answers 404 every time). Treating that as
    /// success was chosen over skipping the stop when the stopped report
    /// lands, because that report now runs without being awaited (it must
    /// not hold up the rebuild), so the stop can't wait on its outcome.
    func stopActiveEncoding(playSessionId: String) async throws {
        endCurrentPlay(playSessionId)
        let path = "\(Self.transcodePath)/stop"
        let (_, status) = try await send(path, query: [("session", playSessionId)])
        guard (200..<300).contains(status) || status == 404 else {
            logger.error("Plex \(path, privacy: .public) answered \(status)")
            throw PlexError.httpStatus(status)
        }
    }

    func getMediaSegments(itemId: String) async throws -> [MediaSegmentDto] {
        let (metadata, _) = try await self.metadata(itemId)
        return PlexTranslator.segments(metadata.markers ?? [])
    }

    /// The request for an external text subtitle, `/library/streams/{id}`
    /// with the token in a header. Nil for embedded tracks (WebVTT in the
    /// playlist), burned-in formats and unknown streams.
    func subtitleRequest(itemId: String, mediaSourceId: String?, subtitleIndex: Int) async -> URLRequest? {
        if lookupStream(subtitleIndex, mediaSourceId: mediaSourceId) == nil {
            _ = try? await metadata(itemId)
        }
        guard let stream = lookupStream(subtitleIndex, mediaSourceId: mediaSourceId),
              let path = stream.deliveryUrl, path.hasPrefix("/"), !Self.burnsIn(stream),
              let url = url(path) else { return nil }
        return authorizedRequest(url)
    }

    /// The picture at one moment of a part, `/library/parts/{id}/indexes/sd/{ms}`:
    /// Plex takes it out of the part's index file. The next one is only asked
    /// for after this answer, so a slow one is given up early.
    func trickplayTileRequest(itemId: String, mediaSourceId: String, width: Int, sheetIndex: Int) async -> URLRequest? {
        guard let part = Int(mediaSourceId), sheetIndex >= 0,
              let url = url("/library/parts/\(part)/indexes/sd/\(sheetIndex * PlexTranslator.pictureInterval)") else { return nil }
        var request = authorizedRequest(url)
        request.timeoutInterval = 10
        return request
    }

    /// The pick through the same `PUT /library/parts/{id}` a stream request
    /// sends (`selectTracks`), against the part's current streams so the
    /// debug journal records what it replaces. A refusal is logged there; a
    /// lookup or transport failure is logged here. Neither reaches playback.
    func storeTrackPicks(_ tracks: StreamTrackRequest, itemId: String) async {
        guard tracks.audioStreamIndex != nil || tracks.subtitleStreamIndex >= 0 || tracks.clearsStoredSubtitle else { return }
        do {
            let (metadata, _) = try await self.metadata(itemId)
            guard let chosen = Self.chooseSource(in: metadata, mediaSourceId: tracks.mediaSourceId) else { return }
            _ = try await selectTracks(tracks, itemId: itemId, partId: chosen.source.id, currentStreams: chosen.streams)
        } catch {
            logger.error("Plex track pick not stored: \(String(describing: error), privacy: .private)")
        }
    }

    private func lookupStream(_ streamId: Int, mediaSourceId: String?) -> MediaStream? {
        let parts = mediaSourceId.flatMap { partCache[$0] }.map { [$0] } ?? Array(partCache.values)
        return parts.lazy.compactMap { $0.streams.first { $0.type == "Subtitle" && $0.index == streamId } }.first
    }

    /// What the decision does to the video, for the player: a re-encode (its
    /// readings don't measure the link) and a re-encode to SDR.
    static func noteVideoDecision(_ decision: PlexDecision, directPlay: Bool, in source: inout MediaSourceInfo) {
        source.videoTranscodeOutputsSDR = !directPlay && videoTranscodeOutputsSDR(decision)
        source.videoIsReencoded = !directPlay && reencodesVideo(decision)
    }

    /// Whether Plex's decision re-encodes the video to SDR: a video
    /// `transcode` whose output names no PQ or HLG transfer. Plex's
    /// decisions for HDR sources answer with an 8-bit H.264 output and no
    /// `colorTrc` (fixture `decision-transcode`), so a missing transfer is
    /// SDR. A copied video keeps its range.
    static func videoTranscodeOutputsSDR(_ decision: PlexDecision) -> Bool {
        guard reencodesVideo(decision) else { return false }
        return !["smpte2084", "arib-std-b67"].contains(decisionVideoStream(decision)?.colorTrc?.lowercased() ?? "")
    }

    /// Whether Plex's decision re-encodes the video: its video stream's
    /// decision (else the part's) is `transcode`. A `copy` remuxes it. The
    /// player reads this where Jellyfin has TranscodeReasons: a re-encode's
    /// segments arrive at encoder speed, so they don't measure the link.
    static func reencodesVideo(_ decision: PlexDecision) -> Bool {
        let part = decision.metadata?.first?.media?.first?.parts?.first
        return (decisionVideoStream(decision)?.decision ?? part?.decision)?.lowercased() == "transcode"
    }

    private static func decisionVideoStream(_ decision: PlexDecision) -> PlexStream? {
        decision.metadata?.first?.media?.first?.parts?.first?.streams?.first { $0.streamType == 1 }
    }
}

// swiftlint:enable function_parameter_count
