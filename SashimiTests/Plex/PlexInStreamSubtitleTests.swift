import XCTest
import AVFoundation
@testable import Sashimi

/// Task 14: Plex subtitles that travel in the stream (embedded text as a
/// segmented WebVTT rendition, burned ASS/SSA/image formats), and the tracks
/// a server really applied. Jellyfin keeps its own behaviour throughout.
@MainActor
final class PlexInStreamSubtitleTests: XCTestCase {
    private func url(_ string: String) throws -> URL { try XCTUnwrap(URL(string: string)) }

    func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private static let subtitleStreamsJSON = """
    [{"Type":"Audio","Index":442529,"Codec":"truehd","Language":"eng"},
     {"Type":"Subtitle","Index":442532,"Codec":"srt","Language":"eng","DisplayTitle":"English","IsExternal":false},
     {"Type":"Subtitle","Index":1442535,"Codec":"srt","Language":"fra","DisplayTitle":"Français (SRT External)",
      "IsExternal":true,"DeliveryUrl":"/library/streams/1442535"}]
    """

    private func plexSource(embeddedOnly: Bool = false) throws -> MediaSourceInfo {
        var streams = try decode([MediaStream].self, Self.subtitleStreamsJSON)
        if embeddedOnly { streams.removeAll { $0.isExternal == true } }
        let data = try JSONEncoder().encode(streams)
        let json = String(bytes: data, encoding: .utf8) ?? "[]"
        return try decode(MediaSourceInfo.self, #"{"Id":"83566","TranscodingUrl":"/video/x.m3u8","MediaStreams":\#(json)}"#)
    }

    /// An embedded text pick on Plex goes into the request (Plex sends it as
    /// a WebVTT rendition); on Jellyfin it stays a sideloaded VTT.
    func testPlexEmbeddedTextPickTravelsInTheStream() throws {
        let streams = try decode([MediaStream].self, Self.subtitleStreamsJSON)
        let plex = PlayerViewModel(client: FakeMediaServerClient(kind: .plex))
        let jellyfin = PlayerViewModel(client: JellyfinClient())
        let embedded = PlaybackTrackMemory.Subtitle(language: "eng", displayTitle: "English", isExternal: false)
        plex.sessionSubtitlePreference = embedded
        jellyfin.sessionSubtitlePreference = embedded
        XCTAssertEqual(plex.trackRequest(mediaSourceId: "83566", streams: streams).subtitleStreamIndex, 442_532)
        XCTAssertEqual(jellyfin.trackRequest(mediaSourceId: "83566", streams: streams).subtitleStreamIndex, -1)

        let external = PlaybackTrackMemory.Subtitle(language: "fra", displayTitle: "Français (SRT External)", isExternal: true)
        plex.sessionSubtitlePreference = external
        XCTAssertEqual(plex.trackRequest(mediaSourceId: "83566", streams: streams).subtitleStreamIndex, -1, "sideloaded")
    }

    func testPickingAnEmbeddedTextTrackOnPlexRebuildsTheStreamWithIt() async throws {
        let fake = FakeMediaServerClient(kind: .plex)
        let source = try plexSource()
        let movieItem = try decode(BaseItemDto.self, #"{"Id":"47673","Name":"m","Type":"Movie","MediaStreams":\#(Self.subtitleStreamsJSON)}"#)
        await fake.configure {
            $0.items = ["47673": movieItem]
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "ps")
        }
        let viewModel = PlayerViewModel(client: fake)
        viewModel.currentItem = movieItem
        viewModel.currentMediaSource = source
        viewModel.player = AVPlayer()
        viewModel.loadSubtitleTracks()
        let track = try XCTUnwrap(viewModel.subtitleTracks.first { $0.index == 442_532 })

        viewModel.selectSubtitleTrack(track)

        // Wait for the request that carries it: on mpv the first request may
        // direct play and so asks for no subtitle, and the re-ask follows
        // (`engineSubtitleRetry`). Stopping at the first request raced that.
        let deadline = Date().addingTimeInterval(5)
        var sent: StreamTrackRequest?
        while Date() < deadline {
            sent = await fake.lastTracks
            if sent?.subtitleStreamIndex == 442_532 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(sent?.subtitleStreamIndex, 442_532, "the rebuilt stream is asked to carry it")
    }

    /// The safety net: a preference never auto-picks a Plex track only the
    /// stream can carry (it would fail to load on every play).
    func testPreferenceNeverAutoPicksAPlexInStreamTrack() throws {
        let settings = PlaybackSettings.shared
        let (enabled, language) = (settings.subtitlesEnabled, settings.preferredSubtitleLanguage)
        defer {
            settings.subtitlesEnabled = enabled
            settings.preferredSubtitleLanguage = language
        }
        settings.subtitlesEnabled = true
        settings.preferredSubtitleLanguage = "eng"

        let plex = PlayerViewModel(client: FakeMediaServerClient(kind: .plex))
        plex.currentMediaSource = try plexSource(embeddedOnly: true)
        plex.selectedSubtitleTrackId = "off"
        plex.applyPreferredSubtitles()
        XCTAssertEqual(plex.selectedSubtitleTrackId, "off")

        settings.preferredSubtitleLanguage = "fra"
        plex.currentMediaSource = try plexSource()
        plex.applyPreferredSubtitles()
        XCTAssertEqual(plex.selectedSubtitleTrackId, "1442535", "a sideloaded track still applies")

        // Jellyfin is unchanged: an embedded text track is a VTT it serves.
        settings.preferredSubtitleLanguage = "eng"
        let jellyfin = PlayerViewModel(client: JellyfinClient())
        jellyfin.currentMediaSource = try plexSource(embeddedOnly: true)
        jellyfin.applyPreferredSubtitles()
        XCTAssertEqual(jellyfin.selectedSubtitleTrackId, "442532")
    }

    func testInStreamLegibleOptionChoice() {
        typealias Option = PlaybackSelection.LegibleCandidate
        let options = [
            Option(language: "en", isForcedOnly: true), Option(language: "en", isForcedOnly: false),
            Option(language: "fr", isForcedOnly: false)
        ]
        XCTAssertEqual(PlaybackSelection.inStreamLegibleOptionIndex(options, language: "eng"), 1, "full track before forced")
        XCTAssertEqual(PlaybackSelection.inStreamLegibleOptionIndex(options, language: "fra"), 2)
        XCTAssertNil(PlaybackSelection.inStreamLegibleOptionIndex(options, language: "deu"), "two full tracks: no guess")
        XCTAssertEqual(PlaybackSelection.inStreamLegibleOptionIndex([Option(language: nil, isForcedOnly: false)], language: "eng"), 0)
        XCTAssertNil(PlaybackSelection.inStreamLegibleOptionIndex([], language: "eng"))
    }

    /// Carried from Task 10: the player's state follows what the server
    /// applied, not what was asked.
    func testRefusedPickLeavesTheMenusOnWhatPlays() async throws {
        var applied = try plexSource()
        applied = MediaSourceInfo(
            id: applied.id, path: nil, container: nil, supportsDirectPlay: false, supportsDirectStream: nil,
            supportsTranscoding: true, transcodingUrl: applied.transcodingUrl, mediaStreams: applied.mediaStreams,
            bitrate: nil, defaultAudioStreamIndex: 442_529
        )
        applied.appliedSubtitleStreamIndex = StreamTrackRequest.noSubtitle
        let requested = StreamTrackRequest(mediaSourceId: "83566", audioStreamIndex: 442_530, subtitleStreamIndex: 442_532)
        let effective = PlayerViewModel.appliedTracks(requested: requested, source: applied)
        XCTAssertEqual(effective.audioStreamIndex, 442_529)
        XCTAssertEqual(effective.subtitleStreamIndex, -1)
        let jellyfinSource = try decode(MediaSourceInfo.self, #"{"Id":"a","DefaultAudioStreamIndex":1}"#)
        XCTAssertEqual(PlayerViewModel.appliedTracks(requested: requested, source: jellyfinSource), requested, "Jellyfin honours the request")

        // Through setupPlayer: the menu does not tick the refused subtitle.
        let fake = FakeMediaServerClient(kind: .plex)
        let stream = try url("http://127.0.0.1:9/x.m3u8")
        await fake.configure {
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [applied], playSessionId: "ps")
            $0.hlsResolution = JellyfinClient.HLSStreamResolution(url: stream, pinnedVariant: false, pinnedMultivariantPlaylist: nil)
        }
        let viewModel = PlayerViewModel(client: fake)
        viewModel.sessionSubtitlePreference = PlaybackTrackMemory.Subtitle(language: "eng", displayTitle: "English", isExternal: false)
        viewModel.selectedSubtitleTrackId = "442532"
        let movieItem = try decode(BaseItemDto.self, #"{"Id":"47673","Name":"m","Type":"Movie","MediaStreams":\#(Self.subtitleStreamsJSON)}"#)
        try? await viewModel.setupPlayer(for: movieItem)
        let sent = await fake.lastTracks
        XCTAssertEqual(sent?.subtitleStreamIndex, 442_532, "asked for")
        XCTAssertEqual(viewModel.activeTrackRequest?.subtitleStreamIndex, -1, "not carried")
        XCTAssertEqual(viewModel.activeAudioStreamIndex, 442_529)
        XCTAssertEqual(viewModel.selectedSubtitleTrackId, "off")
    }

    private func withSubtitleSettings(enabled: Bool, language: String, _ body: () async throws -> Void) async rethrows {
        let settings = PlaybackSettings.shared
        let saved = (settings.subtitlesEnabled, settings.preferredSubtitleLanguage)
        defer {
            settings.subtitlesEnabled = saved.0
            settings.preferredSubtitleLanguage = saved.1
        }
        settings.subtitlesEnabled = enabled
        settings.preferredSubtitleLanguage = language
        try await body()
    }

    /// Ruling (round 2): "subtitles on" holds for a Plex embedded text track
    /// from the first request, with no rebuild.
    func testSubtitlesOnAsksPlexForThePreferredEmbeddedTrackFirstTime() async throws {
        let streams = try decode([MediaStream].self, Self.subtitleStreamsJSON)
        let plex = PlayerViewModel(client: FakeMediaServerClient(kind: .plex))
        let jellyfin = PlayerViewModel(client: JellyfinClient())
        try await withSubtitleSettings(enabled: true, language: "eng") {
            XCTAssertEqual(plex.trackRequest(mediaSourceId: "83566", streams: streams).subtitleStreamIndex, 442_532)
            XCTAssertEqual(jellyfin.trackRequest(mediaSourceId: "83566", streams: streams).subtitleStreamIndex, -1, "Jellyfin unchanged")
        }
        try await withSubtitleSettings(enabled: true, language: "fra") {
            XCTAssertEqual(plex.trackRequest(mediaSourceId: "83566", streams: streams).subtitleStreamIndex, -1, "external: sideloaded")
        }
        try await withSubtitleSettings(enabled: false, language: "eng") {
            XCTAssertEqual(plex.trackRequest(mediaSourceId: "83566", streams: streams).subtitleStreamIndex, -1, "subtitles off")
        }
        try await withSubtitleSettings(enabled: true, language: "eng") {
            plex.sessionSubtitlePreference = PlaybackTrackMemory.Subtitle(
                language: "fra", displayTitle: "Français (SRT External)", isExternal: true
            )
            XCTAssertEqual(plex.trackRequest(mediaSourceId: "83566", streams: streams).subtitleStreamIndex, -1, "a pick wins")
        }
    }

    /// Fix wave item 8: the request-time pick uses the same audio-language
    /// hint as `applyPreferredSubtitles`, so with no language match it asks
    /// for the forced track for the audio, the one the player will select.
    func testRequestTimePickTakesTheForcedTrackForTheAudio() async throws {
        let streams = try decode([MediaStream].self, """
        [{"Type":"Audio","Index":10,"Codec":"aac","Language":"jpn","IsDefault":true},
         {"Type":"Subtitle","Index":20,"Codec":"srt","Language":"eng","DisplayTitle":"English","IsExternal":false,"IsDefault":true},
         {"Type":"Subtitle","Index":30,"Codec":"srt","Language":"jpn","DisplayTitle":"Japanese (Forced)","IsExternal":false,
          "IsForced":true}]
        """)
        let plex = PlayerViewModel(client: FakeMediaServerClient(kind: .plex))
        try await withSubtitleSettings(enabled: true, language: "ger") {
            XCTAssertEqual(plex.trackRequest(mediaSourceId: "83566", streams: streams).subtitleStreamIndex, 30)
        }
    }

    /// PR 1 review item 8: when the request names no audio, the hint falls
    /// back to the source's default audio (Plex's stored pick), then the
    /// first track, as `activeAudioStreamIndex` does. Anime: English audio
    /// first, Japanese stored, so the forced Japanese track is asked for.
    func testRequestTimePickUsesTheSourceDefaultAudioWhenTheRequestNamesNone() async throws {
        let streamsJSON = """
        [{"Type":"Audio","Index":1,"Codec":"aac","Language":"eng"},
         {"Type":"Audio","Index":2,"Codec":"aac","Language":"jpn","IsDefault":true},
         {"Type":"Subtitle","Index":20,"Codec":"srt","Language":"eng","DisplayTitle":"English (Forced)","IsExternal":false,
          "IsForced":true},
         {"Type":"Subtitle","Index":30,"Codec":"srt","Language":"jpn","DisplayTitle":"Japanese (Forced)","IsExternal":false,
          "IsForced":true}]
        """
        let streams = try decode([MediaStream].self, streamsJSON)
        let source = try decode(
            MediaSourceInfo.self,
            #"{"Id":"83566","DefaultAudioStreamIndex":2,"TranscodingUrl":"/video/x.m3u8","MediaStreams":\#(streamsJSON)}"#
        )
        let plex = PlayerViewModel(client: FakeMediaServerClient(kind: .plex))
        let settings = PlaybackSettings.shared
        let savedAudio = settings.preferredAudioLanguage
        settings.preferredAudioLanguage = ""
        defer { settings.preferredAudioLanguage = savedAudio }
        try await withSubtitleSettings(enabled: true, language: "ger") {
            let request = plex.trackRequest(mediaSourceId: "83566", streams: streams, source: source)
            XCTAssertNil(request.audioStreamIndex, "the request names no audio")
            XCTAssertEqual(request.subtitleStreamIndex, 30, "forced track for the stored Japanese audio")
            XCTAssertEqual(plex.trackRequest(mediaSourceId: "83566", streams: streams).subtitleStreamIndex, 20,
                           "no source: the first audio track")
        }
    }

    func testPreferenceSelectsAnEmbeddedTrackTheStreamAlreadyCarries() async throws {
        let fake = FakeMediaServerClient(kind: .plex)
        let plex = PlayerViewModel(client: fake)
        plex.currentMediaSource = try plexSource(embeddedOnly: true)
        plex.activeTrackRequest = StreamTrackRequest(mediaSourceId: "83566", subtitleStreamIndex: 442_532)
        plex.selectedSubtitleTrackId = "off"
        try await withSubtitleSettings(enabled: true, language: "eng") {
            plex.applyPreferredSubtitles()
        }
        XCTAssertEqual(plex.selectedSubtitleTrackId, "442532")
        XCTAssertFalse(plex.transitionState.isTransitioning, "no rebuild: the stream carries it")
        try await Task.sleep(for: .milliseconds(50))
        let calls = await fake.calls
        XCTAssertFalse(calls.contains { $0.hasPrefix("getPlaybackInfo(") })
    }

    /// Turning an in-stream subtitle off tells Plex to store "none"; other
    /// rebuilds leave the stored pick alone.
    func testTurningAnInStreamSubtitleOffClearsTheStoredPick() async throws {
        let fake = FakeMediaServerClient(kind: .plex)
        let source = try plexSource()
        let movieItem = try decode(BaseItemDto.self, #"{"Id":"47673","Name":"m","Type":"Movie","MediaStreams":\#(Self.subtitleStreamsJSON)}"#)
        await fake.configure { $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "ps") }
        let viewModel = PlayerViewModel(client: fake)
        viewModel.currentItem = movieItem
        viewModel.currentMediaSource = source
        viewModel.player = AVPlayer()
        viewModel.activeTrackRequest = StreamTrackRequest(mediaSourceId: "83566", subtitleStreamIndex: 442_532)

        try await withSubtitleSettings(enabled: true, language: "eng") {
            viewModel.disableSubtitles()
            let deadline = Date().addingTimeInterval(5)
            var sent: StreamTrackRequest?
            while Date() < deadline {
                sent = await fake.lastTracks
                if sent != nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(sent?.clearsStoredSubtitle, true)
            XCTAssertEqual(sent?.subtitleStreamIndex, -1)
        }
        let settled = Date().addingTimeInterval(5)
        while viewModel.transitionState.isTransitioning, Date() < settled {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(viewModel.clearsStoredSubtitle, "only for that rebuild")
        XCTAssertFalse(viewModel.trackRequest(mediaSourceId: "83566", streams: []).clearsStoredSubtitle)
    }
}

// MARK: - Selecting the stream's own text rendition (task 20, B4)

extension PlexInStreamSubtitleTests {
    /// An HLS multivariant playlist, optionally with one WebVTT rendition.
    /// Its variants don't say `CLOSED-CAPTIONS=NONE`, like Plex's, so
    /// AVFoundation adds a closed-caption option to the legible group.
    static func playlist(rendition: String?) -> String {
        let media = rendition.map { attributes in
            "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",\(attributes)URI=\"http://127.0.0.1:9/s/subs.m3u8\"\n"
        } ?? ""
        let group = rendition == nil ? "" : ",SUBTITLES=\"subs\""
        return "#EXTM3U\n" + media
            + "#EXT-X-STREAM-INF:BANDWIDTH=4000000,CODECS=\"avc1.640028,mp4a.40.2\"\(group)\n"
            + "http://127.0.0.1:9/s/index.m3u8\n"
    }

    struct Picked {
        let viewModel: PlayerViewModel
        let item: AVPlayerItem
        /// Kept alive: the asset holds its resource loader weakly.
        let loader: HLSPlaylistResourceLoader
    }

    /// A Plex player whose item is `playlist`, served from memory, with the
    /// embedded English track picked.
    func pickEmbeddedEnglish(on playlist: String, codec: String = "srt", becomeReady: Bool = true) async throws -> Picked {
        let loader = try XCTUnwrap(HLSPlaylistResourceLoader(playlist: playlist))
        let item = AVPlayerItem(asset: loader.makeAsset())
        let viewModel = PlayerViewModel(client: FakeMediaServerClient(kind: .plex))
        viewModel.currentItem = try decode(BaseItemDto.self, #"{"Id":"47673","Name":"m","Type":"Movie"}"#)
        let streams = #"[{"Type":"Subtitle","Index":442532,"Codec":"\#(codec)","Language":"eng","DisplayTitle":"English","IsExternal":false}]"#
        viewModel.currentMediaSource = try decode(
            MediaSourceInfo.self, #"{"Id":"83566","TranscodingUrl":"/video/x.m3u8","MediaStreams":\#(streams)}"#
        )
        viewModel.player = AVPlayer(playerItem: item)
        viewModel.loadSubtitleTracks()
        let track = try XCTUnwrap(viewModel.subtitleTracks.first { $0.index == 442_532 })
        viewModel.selectedSubtitleTrackId = track.id
        await viewModel.selectInStreamTextSubtitle(track)
        // What the item status observer does at readyToPlay (an item from
        // an in-memory playlist never gets there in a test).
        if becomeReady { viewModel.applyPendingInStreamSubtitle(on: item) }
        return Picked(viewModel: viewModel, item: item, loader: loader)
    }

    /// The device bug: the stream carried no subtitle rendition AVPlayer
    /// could show, the synthesized closed-caption option was "selected", and
    /// nothing said so.
    func testNoSubtitleRenditionSaysSoInsteadOfPickingClosedCaptions() async throws {
        let picked = try await pickEmbeddedEnglish(on: Self.playlist(rendition: nil))
        let viewModel = picked.viewModel
        let group = try await picked.item.asset.loadMediaSelectionGroup(for: .legible)
        XCTAssertEqual(group?.options.map(\.mediaType), [.closedCaption], "AVFoundation's own caption option")
        XCTAssertEqual(viewModel.playbackNotice, "Couldn't load subtitles: English")
        XCTAssertEqual(viewModel.selectedSubtitleTrackId, "off", "no checkmark on a track that isn't showing")
    }

    /// A rendition without a LANGUAGE is still the one to show: it is the
    /// stream's only subtitle. The caption option doesn't make it ambiguous.
    func testUnlabelledRenditionIsSelectedOverTheCaptionOption() async throws {
        let picked = try await pickEmbeddedEnglish(
            on: Self.playlist(rendition: #"NAME="English",DEFAULT=NO,AUTOSELECT=NO,"#)
        )
        let (viewModel, item) = (picked.viewModel, picked.item)
        let loaded = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let group = try XCTUnwrap(loaded)
        XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: group)?.mediaType, .subtitle)
        XCTAssertNil(viewModel.playbackNotice)
        XCTAssertEqual(viewModel.selectedSubtitleTrackId, "442532")
    }

    func testLabelledRenditionIsSelected() async throws {
        let picked = try await pickEmbeddedEnglish(
            on: Self.playlist(rendition: #"NAME="English",LANGUAGE="eng",DEFAULT=NO,AUTOSELECT=NO,"#)
        )
        let (viewModel, item) = (picked.viewModel, picked.item)
        let loaded = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let group = try XCTUnwrap(loaded)
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        XCTAssertEqual(selected?.mediaType, .subtitle)
        XCTAssertEqual(selected?.extendedLanguageTag, "eng")
        XCTAssertNil(viewModel.playbackNotice)
    }
}

// MARK: - One track pick, one PUT and one decision (task 20)

extension PlexInStreamSubtitleTests {
    /// Plex stream ids are the same whichever id names the source, so a
    /// response naming the part (not the item id the first request used)
    /// is no reason to ask again. Each pick used to send the PUT and the
    /// decision twice.
    func testPlexAsksForTheTracksOnce() async throws {
        // AVPlayer's path: with Automatic the default, mpv would play it.
        setPlayerEngine(.apple)
        var source = try plexSource(embeddedOnly: true)
        source.appliedSubtitleStreamIndex = 442_532
        let fake = FakeMediaServerClient(kind: .plex)
        let stream = try url("http://127.0.0.1:9/x.m3u8")
        await fake.configure {
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "ps")
            $0.hlsResolution = JellyfinClient.HLSStreamResolution(url: stream, pinnedVariant: false, pinnedMultivariantPlaylist: nil)
        }
        let viewModel = PlayerViewModel(client: fake)
        viewModel.sessionSubtitlePreference = PlaybackTrackMemory.Subtitle(language: "eng", displayTitle: "English", isExternal: false)
        let movieItem = try decode(BaseItemDto.self, #"{"Id":"47673","Name":"m","Type":"Movie","MediaStreams":\#(Self.subtitleStreamsJSON)}"#)
        try? await viewModel.setupPlayer(for: movieItem)
        let requests = await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(viewModel.activeTrackRequest?.subtitleStreamIndex, 442_532)
    }

    /// Jellyfin still asks again when the response names another source: it
    /// honours the indexes only for the source `MediaSourceId` names.
    func testJellyfinStillRetriesForAnotherSource() {
        let sent = StreamTrackRequest(mediaSourceId: "item", audioStreamIndex: 1, subtitleStreamIndex: -1)
        var resolved = sent
        resolved.mediaSourceId = "other-source"
        XCTAssertTrue(PlaybackSelection.needsTrackRetry(sent: sent, resolved: resolved, serverAudioStreamIndex: 1))
        XCTAssertFalse(PlaybackSelection.needsTrackRetry(
            sent: sent, resolved: resolved, serverAudioStreamIndex: 1, sourceIdentifiesStreams: false
        ))
    }
}

// MARK: - Real closed captions (review round 1)

extension PlexInStreamSubtitleTests {
    /// A CEA-608 track lives in the video itself: AVFoundation's caption
    /// option is the only way to show it, so for that codec it stays a
    /// candidate.
    func testCEA608TrackSelectsTheCaptionOption() async throws {
        let picked = try await pickEmbeddedEnglish(on: Self.playlist(rendition: nil), codec: "eia_608")
        let loaded = try await picked.item.asset.loadMediaSelectionGroup(for: .legible)
        let group = try XCTUnwrap(loaded)
        XCTAssertEqual(picked.item.currentMediaSelection.selectedMediaOption(in: group)?.mediaType, .closedCaption)
        XCTAssertNil(picked.viewModel.playbackNotice)
        XCTAssertEqual(picked.viewModel.selectedSubtitleTrackId, "442532")
    }

    /// When Plex turns the 608 track into a WebVTT rendition, that rendition
    /// (in the track's language) wins over the caption option.
    func testCEA608TrackPrefersARenditionInItsLanguage() async throws {
        let picked = try await pickEmbeddedEnglish(
            on: Self.playlist(rendition: #"NAME="English",LANGUAGE="eng",DEFAULT=NO,AUTOSELECT=NO,"#), codec: "eia_608"
        )
        let loaded = try await picked.item.asset.loadMediaSelectionGroup(for: .legible)
        let group = try XCTUnwrap(loaded)
        XCTAssertEqual(picked.item.currentMediaSelection.selectedMediaOption(in: group)?.mediaType, .subtitle)
    }

    func testClosedCaptionCodecs() {
        for codec in ["eia_608", "EIA_708", "cea_608", "cea708"] {
            XCTAssertTrue(PlayerViewModel.isClosedCaptionCodec(codec), codec)
        }
        for codec in ["srt", "subrip", "mov_text", "webvtt", nil] as [String?] {
            XCTAssertFalse(PlayerViewModel.isClosedCaptionCodec(codec), codec ?? "nil")
        }
    }
}
