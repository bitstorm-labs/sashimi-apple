// swiftlint:disable file_length - one cohesive suite over PlexClient playback sharing private fixtures; splitting would mean widening them.
import XCTest
@testable import Sashimi

/// `PlexClient`'s playback surface: the decision call, direct play, the
/// universal HLS transcode, subtitles, stop and skip markers.
///
/// The movie fixture (ratingKey 47673, part 83566) has embedded SRT 442532,
/// PGS 1442534 and external SRT 1442535 (`/library/streams/1442535`).
final class PlexPlaybackTests: XCTestCase {
    private let suite = "PlexPlaybackTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard
    private let base = "https://plex.example:32400"
    private let token = "server-token"
    private let itemId = "47673"
    private let partId = "83566"
    private let decisionPath = "/video/:/transcode/universal/decision"
    private let metadataPath = "/library/metadata/47673"
    private let journalDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("PlexPlaybackTests-\(UUID().uuidString)", isDirectory: true)

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
    }

    override func tearDown() {
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: journalDirectory)
        super.tearDown()
    }

    /// `bandwidthStore` defaults to an isolated store that measured a fast
    /// link, so Auto's cap only decides where a test gives its own store.
    private func makeClient(
        base: String? = nil, bandwidthStore: BandwidthMeasurementStore? = nil
    ) async throws -> PlexClient {
        let baseURL = try XCTUnwrap(URL(string: base ?? self.base))
        let fastLink = BandwidthMeasurementStore(defaults: defaults)
        fastLink.record(bitsPerSecond: 500_000_000, for: baseURL)
        let client = PlexClient(
            serverID: "server-1", baseURL: baseURL, token: token,
            accountUUID: "account-uuid", machineIdentifier: "machine-1", defaults: defaults,
            bandwidthStore: bandwidthStore ?? fastLink
        )
        #if DEBUG
        // Track picks are journaled; keep that out of the simulator's real Caches.
        await client.setProgressJournal(journal)
        #endif
        return client
    }

    #if DEBUG
    private lazy var journal = PlexProgressJournal(directory: journalDirectory)
    #endif

    private func route(_ key: String, fixture: String, status: Int = 200) throws {
        JellyfinRouteStub.routes[key] = (status, try XCTUnwrap(String(bytes: PlexFixture.load(fixture), encoding: .utf8)))
    }

    /// The movie's metadata plus the given decision fixture.
    private func routeMovie(decision: String) throws {
        try route("GET \(metadataPath)", fixture: "metadata-movie")
        try route("GET \(decisionPath)", fixture: decision)
        JellyfinRouteStub.routes["PUT /library/parts/\(partId)"] = (200, "")
    }

    private func decisionRequest() throws -> JellyfinRouteStub.Recorded {
        let requests = JellyfinRouteStub.requests("GET", decisionPath)
        XCTAssertEqual(requests.count, 1, "expected exactly one decision call")
        return try XCTUnwrap(requests.first)
    }

    private func play(
        _ client: PlexClient, engine: PlaybackEngineKind = .avFoundation, maxBitrate: Int? = nil,
        maxWidth: Int? = nil, forceDirectPlay: Bool = false, forceTranscode: Bool = false,
        tracks: StreamTrackRequest? = nil
    ) async throws -> PlaybackInfoResponse {
        try await client.getPlaybackInfo(
            itemId: itemId, itemType: .movie, engine: engine, maxBitrate: maxBitrate, maxWidth: maxWidth,
            forceDirectPlay: forceDirectPlay, forceTranscode: forceTranscode,
            allowVideoStreamCopy: true, allowAudioStreamCopy: true, tracks: tracks
        )
    }

    private func subtitleTracks(_ streamId: Int) -> StreamTrackRequest {
        StreamTrackRequest(mediaSourceId: partId, audioStreamIndex: nil, subtitleStreamIndex: streamId)
    }

    // MARK: Direct play and transcode

    func testMPVAsksPlexForDirectPlayOfMKV() async throws {
        try routeMovie(decision: "decision-directplay")
        let response = try await play(try await makeClient(), engine: .mpv)
        XCTAssertNil(response.mediaSources?.first?.transcodingUrl)
        XCTAssertEqual(response.mediaSources?.first?.supportsDirectPlay, true)
        // The fixture's decision says direct play whatever was asked: only
        // the request shows mpv asked for it.
        XCTAssertEqual(try decisionRequest().query["directPlay"], "1")
    }

    func testDirectPlayWhenDecisionSaysDirectPlay() async throws {
        try routeMovie(decision: "decision-directplay")
        // The fixture is an MKV, which only the VLC engine plays directly.
        let response = try await play(try await makeClient(), engine: .vlc)
        let source = try XCTUnwrap(response.mediaSources?.first)
        XCTAssertEqual(source.id, partId)
        XCTAssertEqual(source.supportsDirectPlay, true)
        XCTAssertNil(source.transcodingUrl)

        let query = try decisionRequest().query
        XCTAssertEqual(query["directPlay"], "1")
        XCTAssertEqual(query["path"], metadataPath)
        XCTAssertEqual(query["mediaIndex"], "0")
        XCTAssertEqual(query["partIndex"], "0")
        XCTAssertEqual(query["protocol"], "hls")
        XCTAssertEqual(query["directStream"], "1")
        XCTAssertEqual(query["directStreamAudio"], "1")
        XCTAssertEqual(query["fastSeek"], "1")
        XCTAssertEqual(query["subtitles"], "none")
        XCTAssertEqual(query["location"], "wan", "plex.example is not a local address")
    }

    func testDeviceThatCannotPlayTheFileTranscodesEvenIfPlexWouldDirectPlay() async throws {
        try routeMovie(decision: "decision-directplay")
        // AVPlayer can't open MKV, so Sashimi never asks for direct play.
        let response = try await play(try await makeClient(), engine: .avFoundation)
        let source = try XCTUnwrap(response.mediaSources?.first)
        XCTAssertEqual(source.supportsDirectPlay, false)
        XCTAssertNotNil(source.transcodingUrl)
        XCTAssertEqual(try decisionRequest().query["directPlay"], "0")
    }

    func testTranscodeWhenDecisionSaysTranscode() async throws {
        try routeMovie(decision: "decision-transcode")
        let response = try await play(try await makeClient(), engine: .vlc)
        let source = try XCTUnwrap(response.mediaSources?.first)
        XCTAssertEqual(source.supportsDirectPlay, false)
        let url = try XCTUnwrap(source.transcodingUrl)
        XCTAssertTrue(url.hasPrefix("/video/:/transcode/universal/start.m3u8?"), url)
        XCTAssertTrue(url.contains("path=%2Flibrary%2Fmetadata%2F"), url)
        XCTAssertFalse(url.contains("X-Plex-Token"), "the token is added only in resolveHLSStreamURL")
        XCTAssertFalse(url.contains(token))

        // AVPlayer can't send headers, so the start URL carries the device
        // identity and the same session as the decision (verified against a
        // real server: without them start.m3u8 answers 400).
        let items = try XCTUnwrap(URLComponents(string: url)?.queryItems)
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        let playSessionId = try XCTUnwrap(response.playSessionId)
        XCTAssertEqual(query["session"], playSessionId)
        XCTAssertEqual(query["X-Plex-Session-Identifier"], playSessionId)
        XCTAssertEqual(query["X-Plex-Client-Identifier"], PlexClientIdentity.identifier(defaults: defaults))
        XCTAssertEqual(query["X-Plex-Product"], "Sashimi")
        XCTAssertEqual(query["path"], try decisionRequest().query["path"])
    }

    /// The TV is not asked for HDR on a Plex video transcode: the decision
    /// re-encodes the HDR10 source to 8-bit H.264 with no HDR transfer.
    func testVideoTranscodeOfHDRSourceOutputsSDR() async throws {
        try routeMovie(decision: "decision-transcode")
        let response = try await play(try await makeClient(), engine: .mpv)
        let source = try XCTUnwrap(response.mediaSources?.first)
        XCTAssertTrue(source.transcodeOutputsSDR)
        XCTAssertEqual(DisplayCriteriaPlan.make(for: source)?.transfer, .sdr)
    }

    func testDirectPlayKeepsTheSourceRange() async throws {
        try routeMovie(decision: "decision-directplay")
        let response = try await play(try await makeClient(), engine: .mpv)
        let source = try XCTUnwrap(response.mediaSources?.first)
        XCTAssertFalse(source.transcodeOutputsSDR)
    }

    func testDecisionSendsTokenInHeaderAndSessionIdentifier() async throws {
        try routeMovie(decision: "decision-transcode")
        let response = try await play(try await makeClient())
        let request = try decisionRequest()
        XCTAssertEqual(request.headers["X-Plex-Token"], token)
        XCTAssertEqual(request.headers["X-Plex-Session-Identifier"], response.playSessionId)
        XCTAssertNil(request.query["X-Plex-Token"])
        XCTAssertEqual(request.query["session"], response.playSessionId)
    }

    func testEachCallStartsAFreshSession() async throws {
        try routeMovie(decision: "decision-transcode")
        let client = try await makeClient()
        let first = try await play(client).playSessionId
        let second = try await play(client).playSessionId
        XCTAssertNotNil(first)
        XCTAssertNotEqual(first, second)
    }

    func testQualityCapSetsBitrateAndResolution() async throws {
        try routeMovie(decision: "decision-transcode")
        let response = try await play(try await makeClient(), engine: .vlc, maxBitrate: 8_000_000, maxWidth: 1920)
        let query = try decisionRequest().query
        XCTAssertEqual(query["maxVideoBitrate"], "8000")
        XCTAssertEqual(query["videoResolution"], "1920x1080")
        // The 33 Mbps source doesn't fit under an 8 Mbps cap.
        XCTAssertEqual(query["directPlay"], "0")
        XCTAssertEqual(response.mediaSources?.first?.supportsDirectPlay, false)
    }

    /// Auto (no explicit cap) asks for the measured bandwidth with
    /// headroom, as on Jellyfin. It used to send no cap at all, so a weak
    /// remote link got the full-bitrate stream and stalled.
    func testAutoSendsTheMeasuredCap() async throws {
        try routeMovie(decision: "decision-transcode")
        let store = BandwidthMeasurementStore(defaults: defaults)
        store.record(bitsPerSecond: 10_000_000, for: try XCTUnwrap(URL(string: base)))
        let response = try await play(try await makeClient(bandwidthStore: store))
        let query = try decisionRequest().query
        XCTAssertEqual(query["maxVideoBitrate"], "8500", "85% of the 10 Mbps measured")
        // No width on Auto's first request (the player's second pass adds one).
        XCTAssertNil(query["videoResolution"])
        // The 33 Mbps source doesn't fit under the measured cap.
        XCTAssertEqual(query["directPlay"], "0")
        let url = try XCTUnwrap(response.mediaSources?.first?.transcodingUrl)
        XCTAssertTrue(url.contains("maxVideoBitrate=8500"), "the stream asks for the same cap")
    }

    func testAutoWithAFastMeasurementStillDirectPlays() async throws {
        try routeMovie(decision: "decision-directplay")
        let store = BandwidthMeasurementStore(defaults: defaults)
        store.record(bitsPerSecond: 90_000_000, for: try XCTUnwrap(URL(string: base)))
        let response = try await play(try await makeClient(bandwidthStore: store), engine: .vlc)
        XCTAssertEqual(try decisionRequest().query["directPlay"], "1", "the 33 Mbps source fits a 76 Mbps cap")
        XCTAssertEqual(response.mediaSources?.first?.supportsDirectPlay, true)
    }

    /// Plex's decision says whether the video is re-encoded; the player reads
    /// it where Jellyfin has TranscodeReasons (link readings, Auto's width).
    func testDecisionReportsAVideoReencode() async throws {
        try routeMovie(decision: "decision-transcode")
        let transcode = try await play(try await makeClient(), engine: .vlc, maxBitrate: 8_000_000)
        XCTAssertEqual(transcode.mediaSources?.first?.videoIsReencoded, true)
        XCTAssertEqual(transcode.mediaSources?.first?.reencodesVideo, true)

        JellyfinRouteStub.reset()
        try routeMovie(decision: "decision-directplay")
        let direct = try await play(try await makeClient())
        XCTAssertEqual(direct.mediaSources?.first?.reencodesVideo, false)
    }

    // MARK: - Surround audio profile

    /// Plex's stock iOS profile turned every 5.1 AC3/E-AC3 source into quiet
    /// stereo MP3. Every request now lets the stream keep AC3/E-AC3.
    func testEveryRequestLetsTheStreamKeepSurroundAudio() async throws {
        try routeMovie(decision: "decision-transcode")
        let response = try await play(try await makeClient(), engine: .vlc, maxBitrate: 8_000_000)
        let extra = try XCTUnwrap(try decisionRequest().query["X-Plex-Client-Profile-Extra"])
        XCTAssertEqual(extra, PlexClient.surroundAudioProfile)
        XCTAssertTrue(extra.hasPrefix("append-transcode-target-codec(type=videoProfile&context=streaming&protocol=hls"), extra)
        XCTAssertTrue(extra.contains("audioCodec=ac3,eac3"), extra)
        // The start URL is built from the same query, so the stream follows
        // the profile the decision was made with.
        let url = try XCTUnwrap(response.mediaSources?.first?.transcodingUrl)
        let start = try XCTUnwrap(URLComponents(string: url)?.queryItems?.first { $0.name == "X-Plex-Client-Profile-Extra" }?.value)
        XCTAssertEqual(start, extra)
    }

    /// A 5.1 source Plex folds to stereo itself (DTS/TrueHD on the stock AAC
    /// target) came out about 8 dB quiet at Plex's default audioBoost of 100.
    /// The decision and the stream both ask for 200 (Roku sends the same).
    func testEveryRequestKeepsTheStereoDownmixAtFullLevel() async throws {
        try routeMovie(decision: "decision-transcode")
        let response = try await play(try await makeClient(), engine: .avFoundation, maxBitrate: 8_000_000)
        XCTAssertEqual(try decisionRequest().query["audioBoost"], "200")
        let url = try XCTUnwrap(response.mediaSources?.first?.transcodingUrl)
        XCTAssertEqual(URLComponents(string: url)?.queryItems?.first { $0.name == "audioBoost" }?.value, "200")
    }

    /// Plex rejects a second streaming HLS video target ("already exists"),
    /// and an appended video codec makes it encode to that codec.
    func testSurroundAudioNeverAddsAVideoTargetOrCodec() {
        for segmented in [false, true] {
            let extra = PlexClient.clientProfileExtra(segmentedSubtitles: segmented)
            XCTAssertFalse(extra.contains("add-transcode-target(type=videoProfile"), extra)
            XCTAssertFalse(extra.contains("videoCodec="), extra)
            XCTAssertTrue(extra.hasPrefix(PlexClient.surroundAudioProfile), extra)
        }
        XCTAssertEqual(
            PlexClient.clientProfileExtra(segmentedSubtitles: true).components(separatedBy: "+"),
            [PlexClient.surroundAudioProfile, PlexClient.webVTTSubtitleProfile]
        )
    }

    func testForceDirectPlaySkipsTheCap() async throws {
        try routeMovie(decision: "decision-directplay")
        let response = try await play(
            try await makeClient(), engine: .avFoundation, maxBitrate: 8_000_000, maxWidth: 1920, forceDirectPlay: true
        )
        let query = try decisionRequest().query
        XCTAssertEqual(query["directPlay"], "1")
        XCTAssertNil(query["maxVideoBitrate"])
        XCTAssertNil(query["videoResolution"])
        XCTAssertEqual(response.mediaSources?.first?.supportsDirectPlay, true)
    }

    func testForceTranscodeBeatsForceDirectPlay() async throws {
        try routeMovie(decision: "decision-directplay")
        let response = try await play(try await makeClient(), engine: .vlc, forceDirectPlay: true, forceTranscode: true)
        XCTAssertEqual(try decisionRequest().query["directPlay"], "0")
        XCTAssertEqual(response.mediaSources?.first?.supportsDirectPlay, false)
        XCTAssertNotNil(response.mediaSources?.first?.transcodingUrl)
    }

    func testVideoResolutionForMaxWidth() {
        XCTAssertEqual(PlexClient.videoResolution(forMaxWidth: 3840), "3840x2160")
        XCTAssertEqual(PlexClient.videoResolution(forMaxWidth: 1920), "1920x1080")
        XCTAssertEqual(PlexClient.videoResolution(forMaxWidth: 1280), "1280x720")
        XCTAssertEqual(PlexClient.videoResolution(forMaxWidth: 854), "854x480")
        XCTAssertEqual(PlexClient.videoResolution(forMaxWidth: 640), "854x480")
        XCTAssertNil(PlexClient.videoResolution(forMaxWidth: nil))
    }

    // MARK: Connection location

    func testLocalPlexDirectAddressIsLan() async throws {
        try routeMovie(decision: "decision-transcode")
        let local = "https://10-0-0-5.0123456789abcdef0123456789abcdef.plex.direct:32400"
        _ = try await play(try await makeClient(base: local))
        XCTAssertEqual(try decisionRequest().query["location"], "lan")
    }

    func testIsLocalAddress() throws {
        let hash = "0123456789abcdef0123456789abcdef"
        XCTAssertTrue(PlexClient.isLocalAddress(URL(string: "http://192.168.1.4:32400")))
        XCTAssertTrue(PlexClient.isLocalAddress(URL(string: "https://192-168-1-4.\(hash).plex.direct:32400")))
        XCTAssertTrue(PlexClient.isLocalAddress(URL(string: "https://172-16-0-9.\(hash).plex.direct:32400")))
        XCTAssertFalse(PlexClient.isLocalAddress(URL(string: "https://192-0-2-1.\(hash).plex.direct:32400")))
        XCTAssertFalse(PlexClient.isLocalAddress(URL(string: "https://plex.example:32400")))
        XCTAssertFalse(PlexClient.isLocalAddress(nil))
    }
}

// MARK: - Subtitles, paywall, AVPlayer URLs, stop and segments

extension PlexPlaybackTests {
    // MARK: Subtitles

    func testBurnsInOnlyImageAndStyledFormats() {
        func sub(_ codec: String, external: Bool = false) -> MediaStream {
            MediaStream(
                type: "Subtitle", codec: codec, language: nil, displayTitle: nil, title: nil, height: nil,
                width: nil, channels: nil, index: 1, isDefault: nil, isExternal: external, isForced: nil,
                videoRangeType: nil, bitRate: nil, deliveryUrl: external ? "/library/streams/1" : nil,
                deliveryMethod: external ? "External" : "Embed"
            )
        }
        for codec in ["pgs", "vobsub", "dvd_subtitle", "dvb_subtitle", "ass", "ssa", "PGS"] {
            XCTAssertTrue(PlexClient.burnsIn(sub(codec)), codec)
        }
        XCTAssertTrue(PlexClient.burnsIn(sub("ass", external: true)))
        // F23: embedded text is delivered as WebVTT, never burned.
        for codec in ["srt", "subrip", "mov_text", "webvtt", "vtt", "text"] {
            XCTAssertFalse(PlexClient.burnsIn(sub(codec)), codec)
            XCTAssertFalse(PlexClient.burnsIn(sub(codec, external: true)), codec)
        }
    }

    func testPGSSubtitleForcesBurnIn() async throws {
        try routeMovie(decision: "decision-transcode")
        let response = try await play(try await makeClient(), engine: .vlc, tracks: subtitleTracks(1_442_534))
        let put = try XCTUnwrap(JellyfinRouteStub.requests("PUT", "/library/parts/\(partId)").first)
        XCTAssertEqual(put.query["subtitleStreamID"], "1442534")
        XCTAssertEqual(put.headers["X-Plex-Token"], token)
        let query = try decisionRequest().query
        XCTAssertEqual(query["subtitles"], "burn")
        XCTAssertEqual(query["directPlay"], "0", "a burned-in subtitle can't direct play")
        XCTAssertEqual(query["X-Plex-Client-Profile-Extra"], PlexClient.surroundAudioProfile, "no WebVTT clause for a burn-in")
        XCTAssertNotNil(response.mediaSources?.first?.transcodingUrl)
        // The track change lands before the decision is asked for.
        let order = JellyfinRouteStub.recorded.map(\.path)
        let putIndex = try XCTUnwrap(order.firstIndex(of: "/library/parts/\(partId)"))
        let decisionIndex = try XCTUnwrap(order.firstIndex(of: decisionPath))
        XCTAssertLessThan(putIndex, decisionIndex)
    }

    /// F23: an embedded text track is not burned (that would re-encode the
    /// video). Plex's transcoder sends it as a WebVTT rendition in the HLS
    /// playlist, with the video stream-copied where it can be.
    func testEmbeddedSRTIsDeliveredAsWebVTTNotBurned() async throws {
        try routeMovie(decision: "decision-transcode")
        let client = try await makeClient()
        let response = try await play(client, engine: .vlc, tracks: subtitleTracks(442_532))
        let put = try XCTUnwrap(JellyfinRouteStub.requests("PUT", "/library/parts/\(partId)").first)
        XCTAssertEqual(put.query["subtitleStreamID"], "442532")
        let query = try decisionRequest().query
        XCTAssertEqual(query["subtitles"], "segmented")
        XCTAssertEqual(query["directPlay"], "0")
        XCTAssertEqual(query["directStream"], "1")
        let extra = try XCTUnwrap(query["X-Plex-Client-Profile-Extra"])
        XCTAssertTrue(extra.contains("type=subtitleProfile"), extra)
        XCTAssertTrue(extra.contains("subtitleCodec=webvtt"), extra)
        // Both additions, in Plex's `+`-joined form: the surround audio one
        // must not be dropped when a subtitle needs its own.
        XCTAssertEqual(extra, PlexClient.surroundAudioProfile + "+" + PlexClient.webVTTSubtitleProfile)
        let url = try XCTUnwrap(response.mediaSources?.first?.transcodingUrl)
        XCTAssertTrue(url.contains("subtitles=segmented"), url)
        XCTAssertTrue(url.contains("X-Plex-Client-Profile-Extra="), url)
        // Not sideloaded either: Plex can't hand out an embedded track as a file.
        let request = await client.subtitleRequest(itemId: itemId, mediaSourceId: partId, subtitleIndex: 442_532)
        XCTAssertNil(request)
    }

    func testExternalSRTIsSideloadedNotBurned() async throws {
        try routeMovie(decision: "decision-transcode")
        let client = try await makeClient()
        _ = try await play(client, engine: .vlc, tracks: subtitleTracks(1_442_535))
        XCTAssertEqual(try decisionRequest().query["subtitles"], "none")

        let request = await client.subtitleRequest(itemId: itemId, mediaSourceId: partId, subtitleIndex: 1_442_535)
        let url = try XCTUnwrap(request?.url)
        XCTAssertEqual(url.path, "/library/streams/1442535")
        XCTAssertEqual(url.host, "plex.example")
        XCTAssertFalse(url.absoluteString.contains(token), "the token travels in a header")
        XCTAssertEqual(request?.value(forHTTPHeaderField: "X-Plex-Token"), token)
    }

    func testSubtitleRequestNilForImageTrackAndUnknownStream() async throws {
        try route("GET \(metadataPath)", fixture: "metadata-movie")
        let client = try await makeClient()
        _ = try await client.getItem(itemId: itemId)
        let pgs = await client.subtitleRequest(itemId: itemId, mediaSourceId: partId, subtitleIndex: 1_442_534)
        XCTAssertNil(pgs)
        let unknown = await client.subtitleRequest(itemId: itemId, mediaSourceId: partId, subtitleIndex: 9)
        XCTAssertNil(unknown)
    }

    func testSubtitleRequestLooksUpTheItemWhenNothingIsCached() async throws {
        try route("GET \(metadataPath)", fixture: "metadata-movie")
        let request = try await makeClient().subtitleRequest(itemId: itemId, mediaSourceId: nil, subtitleIndex: 1_442_535)
        XCTAssertEqual(request?.url?.path, "/library/streams/1442535")
    }

    func testAudioPickIsSentWithNoSubtitle() async throws {
        try routeMovie(decision: "decision-transcode")
        let tracks = StreamTrackRequest(mediaSourceId: partId, audioStreamIndex: 442_530)
        let response = try await play(try await makeClient(), tracks: tracks)
        let put = try XCTUnwrap(JellyfinRouteStub.requests("PUT", "/library/parts/\(partId)").first)
        XCTAssertEqual(put.query["audioStreamID"], "442530")
        XCTAssertNil(put.query["subtitleStreamID"], "an audio-only pick leaves the stored subtitle alone")
        XCTAssertEqual(response.mediaSources?.first?.defaultAudioStreamIndex, 442_530)
    }

    /// An audio index the app derived from its own language setting is not
    /// a pick: Plex stores picks on the viewer's account for every Plex app,
    /// so no PUT carries it. It still reaches this stream: the decision and
    /// start query name it, so a transcode plays the Settings language over
    /// the account's stored track (the fixture's stored audio is 442529).
    func testASettingsLanguageAudioIndexReachesTheStreamButNotTheAccount() async throws {
        try routeMovie(decision: "decision-transcode")
        var tracks = StreamTrackRequest(mediaSourceId: partId, audioStreamIndex: 442_530)
        tracks.audioFromPreference = true
        let response = try await play(try await makeClient(), tracks: tracks)
        XCTAssertTrue(JellyfinRouteStub.requests("PUT", "/library/parts/\(partId)").isEmpty)
        XCTAssertEqual(try decisionRequest().query["audioStreamID"], "442530")
        let source = try XCTUnwrap(response.mediaSources?.first)
        let url = try XCTUnwrap(source.transcodingUrl)
        XCTAssertTrue(url.contains("audioStreamID=442530"), url)
        XCTAssertEqual(source.defaultAudioStreamIndex, 442_530, "the Settings-language track is what plays")
    }

    /// An explicit pick is stored with the PUT as before, and not repeated
    /// in the stream query.
    func testAnExplicitAudioPickIsStoredNotSentPerStream() async throws {
        try routeMovie(decision: "decision-transcode")
        let tracks = StreamTrackRequest(mediaSourceId: partId, audioStreamIndex: 442_530)
        _ = try await play(try await makeClient(), tracks: tracks)
        XCTAssertEqual(JellyfinRouteStub.requests("PUT", "/library/parts/\(partId)").first?.query["audioStreamID"], "442530")
        XCTAssertNil(try decisionRequest().query["audioStreamID"])
    }

    /// Turning an in-stream subtitle off is a choice: Plex stores "none".
    func testExplicitSubtitleOffStoresNone() async throws {
        try routeMovie(decision: "decision-transcode")
        var tracks = StreamTrackRequest(mediaSourceId: partId)
        tracks.clearsStoredSubtitle = true
        _ = try await play(try await makeClient(), tracks: tracks)
        let put = try XCTUnwrap(JellyfinRouteStub.requests("PUT", "/library/parts/\(partId)").first)
        XCTAssertEqual(put.query["subtitleStreamID"], "0")
        XCTAssertNil(put.query["audioStreamID"])
    }

    /// A friend's shared server may refuse to store a track pick. Playback
    /// goes on with the server's stored tracks instead of failing.
    func testRefusedTrackSelectionStillPlays() async throws {
        try routeMovie(decision: "decision-transcode")
        JellyfinRouteStub.routes["PUT /library/parts/\(partId)"] = (403, "")
        let response = try await play(try await makeClient(), engine: .vlc, tracks: subtitleTracks(1_442_534))
        XCTAssertEqual(JellyfinRouteStub.requests("PUT", "/library/parts/\(partId)").count, 1)
        // The server didn't store the pick, so nothing is burned in for it.
        XCTAssertEqual(try decisionRequest().query["subtitles"], "none")
        XCTAssertNotNil(response.mediaSources?.first?.transcodingUrl)
    }

    /// Carried from Task 10: after a refused pick the response names the
    /// tracks really in force (the stored audio, no in-stream subtitle), so
    /// the player's menus don't tick what isn't playing.
    func testRefusedTrackSelectionReportsTheStoredTracks() async throws {
        try routeMovie(decision: "decision-transcode")
        JellyfinRouteStub.routes["PUT /library/parts/\(partId)"] = (403, "")
        let tracks = StreamTrackRequest(mediaSourceId: partId, audioStreamIndex: 442_530, subtitleStreamIndex: 442_532)
        let response = try await play(try await makeClient(), tracks: tracks)
        let source = try XCTUnwrap(response.mediaSources?.first)
        XCTAssertEqual(source.defaultAudioStreamIndex, 442_529, "the stored (selected) audio plays")
        XCTAssertEqual(source.appliedSubtitleStreamIndex, StreamTrackRequest.noSubtitle)
        XCTAssertEqual(try decisionRequest().query["subtitles"], "none")
    }

    /// mpv switches tracks itself, so its picks are stored apart from any
    /// decision call (review focus 5): Off stores "none" with one PUT, and a
    /// refused PUT neither throws nor touches playback.
    func testPlexSubtitleOffStoresNoneOnceAndSurvivesRefusal() async throws {
        try routeMovie(decision: "decision-directplay")
        let client = try await makeClient()
        let off = StreamTrackRequest(
            mediaSourceId: partId, audioStreamIndex: nil, subtitleStreamIndex: -1, clearsStoredSubtitle: true
        )

        await client.storeTrackPicks(off, itemId: itemId)

        let puts = JellyfinRouteStub.requests("PUT", "/library/parts/\(partId)")
        XCTAssertEqual(puts.count, 1)
        XCTAssertEqual(puts.first?.query["subtitleStreamID"], "0")
        XCTAssertNil(puts.first?.query["audioStreamID"])
        XCTAssertNil(puts.first?.query["X-Plex-Token"], "the token travels in a header")
        XCTAssertTrue(JellyfinRouteStub.requests("GET", decisionPath).isEmpty, "storing a pick asks for no stream")

        JellyfinRouteStub.routes["PUT /library/parts/\(partId)"] = (403, "")
        await client.storeTrackPicks(off, itemId: itemId)
        XCTAssertEqual(JellyfinRouteStub.requests("PUT", "/library/parts/\(partId)").count, 2)

        // A request naming nothing to store sends nothing.
        await client.storeTrackPicks(StreamTrackRequest(mediaSourceId: partId), itemId: itemId)
        XCTAssertEqual(JellyfinRouteStub.requests("PUT", "/library/parts/\(partId)").count, 2)
    }

    /// An audio pick on mpv stores the audio alone: the viewer's stored
    /// subtitle is left as it is.
    func testPlexAudioPickStoresAudioOnly() async throws {
        try routeMovie(decision: "decision-directplay")
        let client = try await makeClient()

        await client.storeTrackPicks(StreamTrackRequest(mediaSourceId: partId, audioStreamIndex: 442_530), itemId: itemId)

        let puts = JellyfinRouteStub.requests("PUT", "/library/parts/\(partId)")
        XCTAssertEqual(puts.count, 1)
        XCTAssertEqual(puts.first?.query["audioStreamID"], "442530")
        XCTAssertNil(puts.first?.query["subtitleStreamID"])
    }

    func testAcceptedTrackSelectionReportsThePick() async throws {
        try routeMovie(decision: "decision-transcode")
        let tracks = StreamTrackRequest(mediaSourceId: partId, audioStreamIndex: 442_530, subtitleStreamIndex: 442_532)
        let response = try await play(try await makeClient(), tracks: tracks)
        let source = try XCTUnwrap(response.mediaSources?.first)
        XCTAssertEqual(source.defaultAudioStreamIndex, 442_530)
        XCTAssertEqual(source.appliedSubtitleStreamIndex, 442_532, "the embedded track travels in the stream")
        // An external track is sideloaded: nothing in the stream.
        JellyfinRouteStub.reset()
        try routeMovie(decision: "decision-transcode")
        let externalResponse = try await play(try await makeClient(), tracks: subtitleTracks(1_442_535))
        let external = try XCTUnwrap(externalResponse.mediaSources?.first)
        XCTAssertEqual(external.appliedSubtitleStreamIndex, StreamTrackRequest.noSubtitle)
    }

    /// The VLC decision (Task 14): VLC is observation-only in phase 1 (the
    /// player is AVPlayer either way), so a subtitle only the stream can
    /// carry still goes through Plex's transcoder; with no such subtitle the
    /// VLC profile may direct play.
    func testVLCEngineStillTranscodesInStreamSubtitles() async throws {
        try routeMovie(decision: "decision-transcode")
        _ = try await play(try await makeClient(), engine: .vlc, tracks: subtitleTracks(442_532))
        var query = try decisionRequest().query
        XCTAssertEqual(query["directPlay"], "0")
        XCTAssertEqual(query["subtitles"], "segmented")

        JellyfinRouteStub.reset()
        try routeMovie(decision: "decision-transcode")
        _ = try await play(try await makeClient(), engine: .vlc, tracks: subtitleTracks(1_442_534))
        query = try decisionRequest().query
        XCTAssertEqual(query["directPlay"], "0")
        XCTAssertEqual(query["subtitles"], "burn")

        JellyfinRouteStub.reset()
        try routeMovie(decision: "decision-transcode")
        _ = try await play(try await makeClient(), engine: .vlc)
        XCTAssertEqual(try decisionRequest().query["directPlay"], "1", "nothing in the stream: VLC can play the file")
    }

    func testTrackSelectionAuthFailureStillThrows() async throws {
        try routeMovie(decision: "decision-transcode")
        JellyfinRouteStub.routes["PUT /library/parts/\(partId)"] = (401, "")
        do {
            _ = try await play(try await makeClient(), tracks: subtitleTracks(1_442_534))
            XCTFail("a revoked token must not be swallowed")
        } catch let error as PlexError {
            XCTAssertEqual(error, .unauthorized)
        }
        XCTAssertTrue(JellyfinRouteStub.requests("GET", decisionPath).isEmpty)
    }

    func testNoTrackRequestChangesNoSelection() async throws {
        try routeMovie(decision: "decision-transcode")
        _ = try await play(try await makeClient())
        _ = try await play(try await makeClient(), tracks: StreamTrackRequest(mediaSourceId: partId))
        XCTAssertTrue(JellyfinRouteStub.requests("PUT", "/library/parts/\(partId)").isEmpty)
    }

    // MARK: Paywall

    func testRemoteRefusalSurfacesPlexText() async throws {
        try routeMovie(decision: "decision-remote-refused")
        do {
            _ = try await play(try await makeClient())
            XCTFail("a refused decision must throw")
        } catch let error as PlexError {
            XCTAssertEqual(
                error, .remotePlaybackRefused(message: "Remote playback requires a Plex Pass or Remote Watch Pass.")
            )
            XCTAssertEqual(error.errorDescription, "Remote playback requires a Plex Pass or Remote Watch Pass.")
        }
        XCTAssertEqual(JellyfinRouteStub.requests("GET", decisionPath).count, 1, "no retry")
        XCTAssertTrue(JellyfinRouteStub.requests("GET", "/video/:/transcode/universal/start.m3u8").isEmpty)
    }

    func testRefusalCarriedOnAn4xxSurfacesPlexText() async throws {
        try routeMovie(decision: "decision-remote-refused")
        try route("GET \(decisionPath)", fixture: "decision-remote-refused", status: 400)
        do {
            _ = try await play(try await makeClient())
            XCTFail("a refused decision must throw")
        } catch let error as PlexError {
            XCTAssertEqual(
                error, .remotePlaybackRefused(message: "Remote playback requires a Plex Pass or Remote Watch Pass.")
            )
        }
        XCTAssertEqual(JellyfinRouteStub.requests("GET", decisionPath).count, 1, "no retry")
    }

    func testDecisionErrorWithoutTextIsAnHTTPError() async throws {
        try route("GET \(metadataPath)", fixture: "metadata-movie")
        JellyfinRouteStub.routes["GET \(decisionPath)"] = (500, "")
        do {
            _ = try await play(try await makeClient())
            XCTFail("expected an error")
        } catch let error as PlexError {
            XCTAssertEqual(error, .httpStatus(500))
        }
    }

    // MARK: URLs for AVPlayer

    func testResolveHLSStreamURLAddsTokenOnlyHere() async throws {
        let path = "/video/:/transcode/universal/start.m3u8?path=%2Flibrary%2Fmetadata%2F47673&session=abc"
        let resolution = try await makeClient().resolveHLSStreamURL(transcodingPath: path)
        let url = try XCTUnwrap(resolution?.url)
        XCTAssertEqual(url.host, "plex.example")
        XCTAssertEqual(url.path, "/video/:/transcode/universal/start.m3u8")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query.first { $0.name == "X-Plex-Token" }?.value, token)
        XCTAssertEqual(query.first { $0.name == "session" }?.value, "abc")
        XCTAssertEqual(resolution?.pinnedVariant, false)
        XCTAssertNil(resolution?.pinnedMultivariantPlaylist)
    }

    func testDirectPlayURLUsesPartKey() async throws {
        try route("GET \(metadataPath)", fixture: "metadata-movie")
        let client = try await makeClient()
        _ = try await client.getItem(itemId: itemId)
        let urlValue = await client.getPlaybackURL(itemId: itemId, mediaSourceId: partId, container: "mkv")
        let url = try XCTUnwrap(urlValue)
        XCTAssertEqual(url.path, "/library/parts/83566/1700000000/file.mkv")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query.first { $0.name == "X-Plex-Token" }?.value, token)
    }

    func testDirectPlayURLFallsBackWithoutACachedPart() async throws {
        let client = try await makeClient()
        let urlValue = await client.getPlaybackURL(itemId: itemId, mediaSourceId: "99", container: nil)
        let url = try XCTUnwrap(urlValue)
        XCTAssertEqual(url.path, "/library/parts/99/0/file.mkv")
        let mp4Value = await client.getPlaybackURL(itemId: itemId, mediaSourceId: "99", container: "mp4")
        let mp4 = try XCTUnwrap(mp4Value)
        XCTAssertEqual(mp4.path, "/library/parts/99/0/file.mp4")
    }

    // MARK: Stop, segments, guards

    func testStopEndsTheSameSession() async throws {
        try routeMovie(decision: "decision-transcode")
        JellyfinRouteStub.routes["GET /video/:/transcode/universal/stop"] = (200, "")
        let client = try await makeClient()
        let response = try await play(client)
        let session = try XCTUnwrap(response.playSessionId)
        try await client.stopActiveEncoding(playSessionId: session)
        let stop = try XCTUnwrap(JellyfinRouteStub.requests("GET", "/video/:/transcode/universal/stop").first)
        XCTAssertEqual(stop.query["session"], session)
        XCTAssertEqual(stop.headers["X-Plex-Token"], token)
    }

    func testNonPlayableTypeRefused() async throws {
        do {
            _ = try await makeClient().getPlaybackInfo(itemId: "1", itemType: .series, engine: .avFoundation)
            XCTFail("a series must not reach the decision call")
        } catch JellyfinError.nonPlayableItem(let type) {
            XCTAssertEqual(type, .series)
        }
        XCTAssertTrue(JellyfinRouteStub.recorded.isEmpty)
    }

    func testMarkersBecomeMediaSegments() async throws {
        try route("GET \(metadataPath)", fixture: "metadata-movie")
        let segments = try await makeClient().getMediaSegments(itemId: itemId)
        XCTAssertEqual(segments.map(\.type), [.intro, .outro])
        XCTAssertEqual(segments.first?.startSeconds, 60)
        XCTAssertEqual(segments.first?.endSeconds, 180)
        XCTAssertEqual(segments.last?.startSeconds, 7980)
        XCTAssertEqual(try XCTUnwrap(JellyfinRouteStub.requests("GET", metadataPath).first).query["includeMarkers"], "1")
    }

    func testBandwidthStatusIsTheMeasuredAutoCap() async throws {
        let store = BandwidthMeasurementStore(defaults: defaults)
        let client = try await makeClient(bandwidthStore: store)
        var status = await client.bandwidthStatus
        XCTAssertNil(status.measuredBitrate)
        XCTAssertGreaterThan(status.cap, 0, "an unmeasured default, never Plex's old 0")
        XCTAssertFalse(status.isLocalServer)
        store.record(bitsPerSecond: 10_000_000, for: try XCTUnwrap(URL(string: base)))
        status = await client.bandwidthStatus
        XCTAssertEqual(status.measuredBitrate, 10_000_000)
        XCTAssertEqual(status.cap, 8_500_000)
        let session = try await client.getOwnSession()
        XCTAssertNil(session)
    }
}

// MARK: - Track-pick journal (DEBUG only)

#if DEBUG
extension PlexPlaybackTests {
    /// The movie's part has TrueHD 442529 selected and no subtitle selected.
    func testTrackPickJournalsTheSelectedStreamsBeforeThePut() async throws {
        try routeMovie(decision: "decision-transcode")
        JellyfinRouteStub.delays["PUT /library/parts/\(partId)"] = 0.5
        let client = try await makeClient()
        let playback = Task { try await self.play(client, tracks: self.subtitleTracks(442532)) }
        let deadline = Date().addingTimeInterval(5)
        while JellyfinRouteStub.requests("PUT", "/library/parts/\(partId)").isEmpty, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let inFlight = await journal.contents(serverMachineIdentifier: "machine-1")
        _ = try await playback.value

        XCTAssertEqual(inFlight?.parts[partId], PlexProgressJournal.PartEntry(
            partId: partId, ratingKey: itemId, audioStreamID: 442529, subtitleStreamID: 0
        ), "recorded before the PUT went out")
        XCTAssertEqual(inFlight?.clientIdentifier, PlexClientIdentity.identifier(defaults: defaults))
    }

    func testSecondTrackPickKeepsTheFirstJournaledPicks() async throws {
        try routeMovie(decision: "decision-transcode")
        let client = try await makeClient()
        _ = try await play(client, tracks: subtitleTracks(442532))
        // The server now reports the new pick as selected.
        let picked = try XCTUnwrap(String(bytes: PlexFixture.load("metadata-movie"), encoding: .utf8))
            .replacingOccurrences(of: "\"id\": 442532,", with: "\"id\": 442532, \"selected\": true,")
        JellyfinRouteStub.routes["GET \(metadataPath)"] = (200, picked)
        _ = try await play(client, tracks: subtitleTracks(1442535))
        XCTAssertEqual(JellyfinRouteStub.requests("PUT", "/library/parts/\(partId)").count, 2)
        let file = await journal.contents(serverMachineIdentifier: "machine-1")
        XCTAssertEqual(file?.parts[partId]?.subtitleStreamID, 0)
    }

    func testTrackPickIsNotSentWhenTheJournalCannotRecord() async throws {
        try routeMovie(decision: "decision-transcode")
        try FileManager.default.createDirectory(at: journalDirectory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: journalDirectory.appendingPathComponent("plex-progress-journal-machine-1.json"))
        let client = try await makeClient()
        do {
            _ = try await play(client, tracks: subtitleTracks(442532))
            XCTFail("an unjournaled track pick must not be sent")
        } catch {}
        XCTAssertTrue(JellyfinRouteStub.requests("PUT", "/library/parts/\(partId)").isEmpty)
    }
}
#endif
