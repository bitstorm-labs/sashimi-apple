import XCTest
@testable import Sashimi

/// A movie playing on a fake mpv engine against a fake server, for the
/// track-selection suites (`MPVTrackSelectionTests`, `MPVTrackSelectionEdgeTests`).
@MainActor
struct MPVTrackPlay {
    let vm: PlayerViewModel
    let engine: FakePlaybackEngine
    let fake: FakeMediaServerClient

    static let staticURL = URL(fileURLWithPath: "/nonexistent/sashimi-mpv-tracks.mkv")

    /// The local copy the stand-in subtitle fetch "downloads" `url` to.
    nonisolated static func localFile(for url: URL) -> URL {
        URL(fileURLWithPath: "/nonexistent/engine-subtitles/\(url.lastPathComponent)")
    }

    /// Every request the stand-in subtitle fetch was given.
    let subtitleFetches: SubtitleFetchLog

    /// Jellyfin: video 0, audio 1 (TrueHD), 2 (AC-3), 3 (commentary),
    /// external SRT 4, embedded SRT 5.
    static let jellyfinStreams = #"""
        {"Type":"Video","Index":0,"VideoRangeType":"SDR"},
        {"Type":"Audio","Index":1,"Language":"eng","Codec":"truehd","DisplayTitle":"English TrueHD","IsDefault":true},
        {"Type":"Audio","Index":2,"Language":"eng","Codec":"ac3","DisplayTitle":"English AC-3"},
        {"Type":"Audio","Index":3,"Language":"eng","Codec":"ac3","DisplayTitle":"Commentary"},
        {"Type":"Subtitle","Index":4,"Codec":"srt","Language":"eng","DisplayTitle":"English SDH","IsExternal":true},
        {"Type":"Subtitle","Index":5,"Codec":"srt","Language":"eng","DisplayTitle":"English SRT"}
        """#

    /// mpv's list for `jellyfinStreams`: aid 1...3 (ff 1...3), sid 1 (ff 5).
    static func jellyfinTracks(_ state: inout PlaybackEngineState) {
        state.audioTracks = [track(1, .audio, ff: 1), track(2, .audio, ff: 2), track(3, .audio, ff: 3)]
        state.subtitleTracks = [track(1, .subtitle, ff: 5)]
        state.selectedAudioTrackID = 1
    }

    static func track(
        _ id: Int, _ kind: EngineTrack.Kind, ff: Int?, external: Bool = false, filename: String? = nil
    ) -> EngineTrack {
        EngineTrack(id: id, kind: kind, language: "eng", title: nil, codec: nil, channels: nil,
                    isDefault: false, isForced: false, isExternal: external, containerIndex: ff,
                    externalFilename: filename)
    }

    /// Loads the movie on mpv; `arrive` (when given) is the track list mpv
    /// then reports. `before` runs on the view model before the load.
    static func start(
        kind: ServerKind = .jellyfin, transcode: Bool = false, streams: String = jellyfinStreams, expectsEngine: Bool = true,
        arrive: ((inout PlaybackEngineState) -> Void)? = jellyfinTracks,
        sourceFields: String = "",
        before: (PlayerViewModel) -> Void = { _ in }
    ) async throws -> MPVTrackPlay {
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"""
            {"Id":"movie-1","Name":"m","Type":"Movie","RunTimeTicks":72000000000,
             "MediaStreams":[{"Type":"Video","Index":0,"VideoRangeType":"SDR"}]}
            """#.utf8))
        let transcodeField = transcode ? #","TranscodingUrl":"/videos/movie-1/master.m3u8""# : ""
        let source = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
            {"Id":"movie-1","Container":"mkv","SupportsDirectPlay":\#(!transcode)\#(transcodeField)\#(sourceFields),
             "MediaStreams":[\#(streams)]}
            """#.utf8))
        let fake = FakeMediaServerClient(kind: kind)
        await fake.configure {
            $0.items = ["movie-1": item]
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "session-1")
            $0.playbackURL = staticURL
            $0.hlsResolution = JellyfinClient.HLSStreamResolution(
                url: staticURL, pinnedVariant: false, pinnedMultivariantPlaylist: nil
            )
        }
        let engine = FakePlaybackEngine(kind: .mpv)
        let vm = PlayerViewModel(client: fake)
        vm.trackMemory = PlaybackTrackMemory(defaults: UserDefaults(suiteName: "MPVTrackPlay-\(UUID())") ?? .standard)
        vm.makePlaybackEngine = { _ in engine }
        let fetches = SubtitleFetchLog()
        vm.fetchEngineSubtitle = { request in
            fetches.append(request)
            return request.url.map(localFile(for:))
        }
        vm.mpvAvailable = true
        vm.displaySupportsDolbyVision = { false }
        before(vm)

        await vm.loadMedia(item: item)
        XCTAssertEqual(vm.engine != nil, expectsEngine)
        // No `loadAllTracks()` here: the view model fills the menus itself
        // when the engine lists its tracks, as on the device.
        if let arrive { engine.emit(arrive) }
        return MPVTrackPlay(vm: vm, engine: engine, fake: fake, subtitleFetches: fetches)
    }

    func playbackInfoCalls() async -> [String] {
        await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
    }

    func storeCalls() async -> [String] {
        await fake.calls.filter { $0.hasPrefix("storeTrackPicks") }
    }
}

extension XCTestCase {
    /// Polls `condition` for up to 3 s; a timeout fails the test.
    @MainActor
    func waitForCondition(
        _ message: String = "condition", file: StaticString = #filePath, line: UInt = #line,
        _ condition: () async -> Bool
    ) async {
        for _ in 0..<300 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out waiting for \(message)", file: file, line: line)
    }

    /// Stores Settings' subtitle and audio choices for the test, restoring
    /// them after.
    @MainActor
    func setTrackSettings(subtitlesEnabled: Bool = false, subtitleLanguage: String = "", audioLanguage: String = "") {
        let settings = PlaybackSettings.shared
        let saved = (settings.subtitlesEnabled, settings.preferredSubtitleLanguage, settings.preferredAudioLanguage)
        settings.subtitlesEnabled = subtitlesEnabled
        settings.preferredSubtitleLanguage = subtitleLanguage
        settings.preferredAudioLanguage = audioLanguage
        addTeardownBlock { @MainActor in
            settings.subtitlesEnabled = saved.0
            settings.preferredSubtitleLanguage = saved.1
            settings.preferredAudioLanguage = saved.2
        }
    }
}

/// The subtitle requests a test's fetch was handed (any thread).
final class SubtitleFetchLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URLRequest] = []

    var requests: [URLRequest] { lock.withLock { stored } }

    func append(_ request: URLRequest) {
        lock.withLock { stored.append(request) }
    }
}
