import Foundation
import AVFoundation
import os

private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "PlayerViewModel")

extension PlayerViewModel {
    /// Shared player setup: resolves stream URL, creates AVPlayer with observers.
    /// `allowVideoStreamCopy` is only ever false on the second recovery
    /// attempt (see attemptPlaybackRecovery) — the normal path always permits
    /// the server to copy the video stream untouched.
    func setupPlayer( // swiftlint:disable:this function_body_length
        for item: BaseItemDto,
        maxBitrate: Int? = nil,
        maxWidth: Int? = nil,
        forceTranscode: Bool = false,
        allowVideoStreamCopy: Bool = true,
        expectedPlaybackGeneration: PlaybackGeneration? = nil
    ) async throws {
        // The Player setting decides the engine, and with it the device
        // profile the server negotiates against (`+Engine`).
        var engine = chooseEngine(for: item, videoRangeType: PlaybackEngineSelection.videoRangeType(in: item.mediaStreams))
        // Original is mpv's alone (the Apple menus don't offer it); a play on
        // AVPlayer, such as an engine fallback, goes back to Auto.
        leaveOriginalQuality(unlessOn: engine)

        // Bitrate precedence: explicit override (quality menu change) →
        // session quality selection → global Settings cap. QualityOption.auto
        // has a nil bitrate, so "Auto" defers to Settings, where 0 = no cap.
        // "Original" (mpv's Quality menu) is the file as it is: no cap at
        // all, not even Settings', direct play forced, and none of Auto's
        // bandwidth wait or constrained retry. An explicit override (a
        // recovery step-down) still wins. Only ever true on mpv (above);
        // recomputed if the engine is re-decided below.
        var (playsOriginal, effectiveBitrate) = requestCaps(maxBitrate: maxBitrate, maxWidth: maxWidth)
        // Read per request: an engine redecided to AVPlayer drops Original.
        var forcesDirectPlay: Bool { playbackSettings.forceDirectPlay || (playsOriginal && engine == .mpv) }
        // The session tier's width travels with its bitrate (the next episode
        // after a pick or a step-down loads through here with no explicit
        // width; the two 720p/480p tiers differ only in bitrate, so a width
        // derived from the bitrate alone would not match the tier).
        let maxWidth = maxWidth ?? selectedQuality.maxWidth

        // The cap in force, and whether it came from a real measurement or a
        // default (the #341/#342 Auto-cap work). An unexplained transcode is
        // almost always this value, and it was previously only visible in the
        // JellyfinClient log, disconnected from the play attempt it belonged to.
        // Adaptive Auto (measured caps, constrained retries, upward
        // renegotiation) is Jellyfin-only. On Plex, Auto sends no cap and
        // Plex's own decision call picks the stream.
        let adaptiveQuality = client.capabilities.adaptiveQuality
        var autoCapApplies = adaptiveQuality && !playsOriginal
        if effectiveBitrate == nil, autoCapApplies {
            // Auto on a remote server whose probe hasn't landed: wait briefly
            // rather than lock the session to the unmeasured default. A later
            // item or quality change reads the measured cap either way.
            await client.waitForBandwidthMeasurement(upTo: .milliseconds(1500))
        }
        let bandwidth = await client.bandwidthStatus
        try requireCurrentPlaybackGeneration(expectedPlaybackGeneration)
        diag(.playbackInfoRequest, [
            PlayerDiagnostics.field("item", item.id),
            PlayerDiagnostics.field("itemType", item.type?.rawValue),
            PlayerDiagnostics.field("requestedBitrate", effectiveBitrate),
            // Plex has no Auto cap: its (0) bandwidth cap is never in force.
            PlayerDiagnostics.field("effectiveCap", effectiveBitrate ?? (autoCapApplies ? bandwidth.cap : nil)),
            PlayerDiagnostics.field(
                "capSource", effectiveBitrate != nil ? "explicit" : (autoCapApplies ? bandwidth.capSource : "none")
            ),
            PlayerDiagnostics.field("measuredBitrate", bandwidth.measuredBitrate),
            PlayerDiagnostics.field("localServer", bandwidth.isLocalServer),
            PlayerDiagnostics.field("sustainedBitrate", bandwidth.sustainedBitrate),
            PlayerDiagnostics.field("maxWidth", maxWidth),
            PlayerDiagnostics.field("forceTranscode", forceTranscode),
            PlayerDiagnostics.field("forceDirectPlay", forcesDirectPlay),
            // Video stream-copy is normally allowed (see getPlaybackInfo): the
            // Apple TV decodes the source codec natively, so the server remuxes
            // + copies rather than re-encodes. False only on the second
            // recovery attempt — the stream-copy HLS seek-freeze
            // (jellyfin#16070, #4188) is handled by the error/stall recovery
            // fallback (attemptPlaybackRecovery), the official-client pattern.
            PlayerDiagnostics.field("allowVideoStreamCopy", allowVideoStreamCopy),
            PlayerDiagnostics.field("allowAudioStreamCopy", audioStreamCopyAllowed)
        ])

        // Whether the server may answer with direct play: anything but a
        // forced transcode (an explicit tier pick, a burn-in at a tier). On
        // mpv such a request asks for no in-stream subtitle (mpv loads it
        // itself, and a subtitle must never force a transcode); a forced
        // transcode carries it, as on AVPlayer. When a request that may
        // direct play comes back a transcode anyway (Auto's cap, a tier
        // carried to the next episode) the subtitle is asked for after all,
        // below (`engineSubtitleRetry`). Original and Auto's first decision
        // are never forced transcodes.
        let mayDirectPlay = !forceTranscode

        // Which audio and subtitle streams to ask for (#590). Resolved from
        // the item's own streams so the common case costs no extra request.
        var tracks = engineTrackRequest(
            trackRequest(mediaSourceId: item.id, streams: item.mediaStreams ?? []), engine: engine, mayDirectPlay: mayDirectPlay
        )
        // The caps of the last request, for the subtitle re-ask.
        var lastCaps: (maxBitrate: Int?, maxWidth: Int?) = (nil, nil)
        func requestPlaybackInfo(maxBitrate: Int?, maxWidth: Int?) async throws -> PlaybackInfoResponse {
            lastCaps = (maxBitrate, maxWidth)
            diag(.playbackInfoRequest, [
                PlayerDiagnostics.field("phase", "tracks"),
                PlayerDiagnostics.field("audioStreamIndex", tracks.audioStreamIndex),
                PlayerDiagnostics.field("subtitleStreamIndex", tracks.subtitleStreamIndex)
            ])
            return try await client.getPlaybackInfo(
                itemId: item.id,
                itemType: item.type,
                engine: engine,
                maxBitrate: maxBitrate,
                maxWidth: maxWidth,
                // A burn-in is a transcode by definition, so it beats Force
                // Direct Play the same way an explicit quality pick does.
                forceDirectPlay: forcesDirectPlay && !tracks.carriesSubtitleInStream,
                forceTranscode: forceTranscode,
                allowVideoStreamCopy: allowVideoStreamCopy,
                allowAudioStreamCopy: audioStreamCopyAllowed,
                tracks: tracks
            )
        }

        var playbackInfo = try await requestPlaybackInfo(maxBitrate: effectiveBitrate, maxWidth: maxWidth)
        try requireCurrentPlaybackGeneration(expectedPlaybackGeneration)
        noteLoadProgress()

        if let redecided = redecidedEngine(for: item, chosen: engine, response: playbackInfo) {
            diag(.streamSelected, [
                PlayerDiagnostics.field("phase", "engine-redecide"),
                PlayerDiagnostics.field("item", item.id),
                PlayerDiagnostics.field("from", engine.rawValue),
                PlayerDiagnostics.field("to", redecided.rawValue)
            ])
            engine = redecided
            // Re-decided off mpv, Original became Auto: ask with Auto's
            // caps (Settings, the measured cap, the constrained retry), not
            // the uncapped request Original made.
            leaveOriginalQuality(unlessOn: engine)
            (playsOriginal, effectiveBitrate) = requestCaps(maxBitrate: maxBitrate, maxWidth: maxWidth)
            autoCapApplies = adaptiveQuality && !playsOriginal
            tracks = engineTrackRequest(
                trackRequest(mediaSourceId: item.id, streams: item.mediaStreams ?? []), engine: engine, mayDirectPlay: mayDirectPlay
            )
            playbackInfo = try await requestPlaybackInfo(maxBitrate: effectiveBitrate, maxWidth: maxWidth)
            try requireCurrentPlaybackGeneration(expectedPlaybackGeneration)
            noteLoadProgress()
        }

        // The response is the authority on the source that will play. When it
        // names a different source, or its streams resolve the viewer's
        // choice differently from the item's (an item handed over without
        // streams resolves nothing), ask again with the right indexes.
        if let resolved = resolvedTrackRetry(
            sent: tracks, source: playbackInfo.mediaSources?.first, engine: engine, mayDirectPlay: mayDirectPlay
        ) {
            tracks = resolved
            playbackInfo = try await requestPlaybackInfo(maxBitrate: effectiveBitrate, maxWidth: maxWidth)
            try requireCurrentPlaybackGeneration(expectedPlaybackGeneration)
            noteLoadProgress()
        }

        // Source-aware retry (Auto path only). The source bitrate is only known
        // from the response, so it takes a second pass: if the link cannot carry
        // this source the server returns a transcode, and left alone that is a
        // heavy, stutter/OOM-prone full-4K re-encode riding the link ceiling
        // (a ~72 Mbps Wi-Fi link vs a 68.8 Mbps 4K remux). Re-request a light
        // 1080p the link comfortably holds. A copyable source never reaches here
        // (no transcodingUrl, or cap >= source), so a wired/fast client keeps
        // native 4K; explicit quality picks and forceTranscode are untouched.
        var requestedBitrateCap: Int?
        if autoCapApplies, effectiveBitrate == nil, maxWidth == nil, !forceTranscode,
           let source = playbackInfo.mediaSources?.first,
           source.transcodingUrl?.isEmpty == false,
           let override = PlaybackSelection.constrainedAutoOverride(
                cap: bandwidth.cap,
                sourceBitrate: source.bitrate,
                isWired: bandwidth.isWired,
                sustainedBitrate: bandwidth.sustainedBitrate
            )
            ?? PlaybackSelection.autoReencodeOverride(
                cap: bandwidth.cap,
                sourceWidth: source.mediaStreams?.first(where: { $0.type == "Video" })?.width,
                transcodeReasons: source.transcodeReasons
            ) {
            diag(.playbackInfoRequest, [
                PlayerDiagnostics.field("phase", "constrained-retry"),
                PlayerDiagnostics.field("sourceBitrate", source.bitrate),
                PlayerDiagnostics.field("cap", bandwidth.cap),
                PlayerDiagnostics.field("isWired", bandwidth.isWired),
                PlayerDiagnostics.field("sustainedBitrate", bandwidth.sustainedBitrate),
                PlayerDiagnostics.field("retryWidth", override.maxWidth),
                PlayerDiagnostics.field("retryBitrate", override.maxBitrate)
            ])
            requestedBitrateCap = override.maxBitrate
            playbackInfo = try await requestPlaybackInfo(maxBitrate: override.maxBitrate, maxWidth: override.maxWidth)
            try requireCurrentPlaybackGeneration(expectedPlaybackGeneration)
            noteLoadProgress()
        }

        if let retry = engineSubtitleRetry(
            engine: engine, mayDirectPlay: mayDirectPlay, sent: tracks, source: playbackInfo.mediaSources?.first
        ) {
            tracks = retry
            playbackInfo = try await requestPlaybackInfo(maxBitrate: lastCaps.maxBitrate, maxWidth: lastCaps.maxWidth)
            try requireCurrentPlaybackGeneration(expectedPlaybackGeneration)
            noteLoadProgress()
        }

        // Plex reports no Auto cap (0): its Auto stream is uncapped (nil).
        activeBitrateCap = requestedBitrateCap ?? effectiveBitrate ?? (autoCapApplies ? bandwidth.cap : nil)
        activeCapIsUnmeasuredDefault = autoCapApplies && effectiveBitrate == nil && !bandwidth.isMeasured

        guard let mediaSource = playbackInfo.mediaSources?.first else {
            diagFailure(.playbackInfoResponse, [
                PlayerDiagnostics.field("item", item.id),
                PlayerDiagnostics.field("outcome", "no-media-source"),
                PlayerDiagnostics.field("sourceCount", playbackInfo.mediaSources?.count ?? 0)
            ])
            throw PlayerError.noMediaSource
        }

        diag(.playbackInfoResponse, [
            PlayerDiagnostics.field("item", item.id),
            PlayerDiagnostics.field("mediaSource", mediaSource.id),
            PlayerDiagnostics.field("playSession", playbackInfo.playSessionId),
            PlayerDiagnostics.field("container", mediaSource.container),
            PlayerDiagnostics.field("supportsDirectPlay", mediaSource.supportsDirectPlay),
            PlayerDiagnostics.field("supportsDirectStream", mediaSource.supportsDirectStream),
            PlayerDiagnostics.field("supportsTranscoding", mediaSource.supportsTranscoding),
            PlayerDiagnostics.field("hasTranscodingUrl", mediaSource.transcodingUrl?.isEmpty == false),
            PlayerDiagnostics.field("videoCodec", mediaSource.videoCodec),
            PlayerDiagnostics.field("audioCodec", mediaSource.audioCodec),
            PlayerDiagnostics.field("sourceBitrate", mediaSource.bitrate),
            PlayerDiagnostics.field("resolution", mediaSource.videoResolution),
            PlayerDiagnostics.field("transcodeReasons", mediaSource.transcodeReasons?.joined(separator: ",") ?? "none")
        ])

        let resolvedURL: URL?
        let streamKind: PlayerDiagnostics.StreamKind
        // Only meaningful for `.transcodeHLS`: whether AVPlayer gets one media
        // playlist pinned out of the master (see `HLSMultivariantPlaylist`, #443).
        var pinnedHLSVariant = false
        // The pinned master with its trickplay image stream kept (#449).
        var pinnedMultivariantPlaylist: String?
        // A remux (video copied) arrives here too: Jellyfin delivers every
        // non-direct-play stream as a TranscodingUrl and has no
        // DirectStreamUrl field at all (#608).
        if let transcodingPath = mediaSource.transcodingUrl, !transcodingPath.isEmpty {
            streamKind = .transcodeHLS
            let resolution = await client.resolveHLSStreamURL(transcodingPath: transcodingPath)
            resolvedURL = resolution?.url
            pinnedHLSVariant = resolution?.pinnedVariant ?? false
            pinnedMultivariantPlaylist = resolution?.pinnedMultivariantPlaylist
            try requireCurrentPlaybackGeneration(expectedPlaybackGeneration)
            noteLoadProgress()
        } else if mediaSource.supportsDirectPlay != false {
            streamKind = .directPlayStatic
            resolvedURL = await client.getPlaybackURL(itemId: item.id, mediaSourceId: mediaSource.id, container: mediaSource.container)
            try requireCurrentPlaybackGeneration(expectedPlaybackGeneration)
        } else {
            // The server offered no transcode/remux URL AND says the source
            // can't direct play (e.g. Force Direct Play against a container
            // this device can't decode). The old behavior built a static
            // stream URL anyway — a stream that bypasses the device profile,
            // which is what forces fMP4 for HEVC — and handed AVPlayer a file
            // it can't render: audio over a black screen instead of an error.
            // Fail loudly instead.
            logger.error("Media source \(mediaSource.id, privacy: .public) is not playable: no stream URLs and SupportsDirectPlay=false")
            diagFailure(.streamSelected, [
                PlayerDiagnostics.field("mediaSource", mediaSource.id),
                PlayerDiagnostics.field("outcome", "source-not-playable")
            ])
            throw PlayerError.sourceNotPlayable
        }

        guard let resolvedURL else {
            diagFailure(.streamSelected, [
                PlayerDiagnostics.field("kind", streamKind.rawValue),
                PlayerDiagnostics.field("outcome", "no-stream-url")
            ])
            throw PlayerError.noStreamURL
        }

        try requireCurrentPlaybackGeneration(expectedPlaybackGeneration)
        playSessionId = playbackInfo.playSessionId
        currentMediaSource = mediaSource
        activeTrackRequest = Self.appliedTracks(requested: tracks, source: mediaSource)
        let requestedSubtitle = tracks.subtitleStreamIndex
        if requestedSubtitle >= 0, activeTrackRequest?.subtitleStreamIndex != requestedSubtitle,
           selectedSubtitleTrackId == "\(requestedSubtitle)" {
            // The server kept its stored tracks: the menu must not tick a
            // subtitle the stream doesn't carry.
            selectedSubtitleTrackId = "off"
        }
        readingsMeasureLink = PlaybackSelection.readingsMeasureLink(
            isTranscode: mediaSource.transcodingUrl?.isEmpty == false,
            transcodeReasons: mediaSource.transcodeReasons,
            carriesSubtitleInStream: tracks.carriesSubtitleInStream,
            allowVideoStreamCopy: allowVideoStreamCopy
        )
        videoResolution = mediaSource.videoResolution
        streamInfo = nil   // stale for the new session; refreshed when the overlay opens

        // Which URL AVPlayer is actually being pointed at. `describe(url:)`
        // keeps the path and drops the query — the query is where api_key lives.
        // `avplayerPlayableContainer` is a pure observation (nothing branches on
        // it): AVPlayer has no Matroska demuxer, so a direct-stream URL ending
        // in .mkv is a stream it cannot render, and that should be visible here
        // rather than inferred from a black screen.
        let container = resolvedURL.pathExtension.lowercased()
        diag(.streamSelected, [
            PlayerDiagnostics.field("kind", streamKind.rawValue),
            PlayerDiagnostics.field("mediaSource", mediaSource.id),
            PlayerDiagnostics.field("playSession", playbackInfo.playSessionId),
            PlayerDiagnostics.field(
                "avplayerPlayableContainer",
                container.isEmpty || container == "m3u8" || DeviceMediaCompatibility.directPlayContainers.contains(container)
            ),
            PlayerDiagnostics.field("pinnedHLSVariant", pinnedHLSVariant),
            PlayerDiagnostics.field("engine", engine.rawValue),
            PlayerDiagnostics.describe(url: resolvedURL)
        ])

        let generation = PlaybackGeneration(itemID: item.id, attempt: playbackAttempt)
        guard engine == .avFoundation else {
            try prepareEngine(engine, url: resolvedURL, generation: generation)
            if activeCapIsUnmeasuredDefault {
                watchForMeasuredBandwidth(generation: generation)
            }
            return
        }
        settleDeferredDisplayCriteria()

        // NOTE: the full URL deliberately goes no further than AVURLAsset. It
        // used to be retained in a published `attemptedURL` property that
        // nothing ever read — a credential (`api_key`) parked in view-model
        // state, one `Text(...)` away from being on screen.
        let asset: AVURLAsset
        let playlistLoader = Self.pinnedPlaylistLoader(for: pinnedMultivariantPlaylist)
        hlsPlaylistLoader = playlistLoader
        if let playlistLoader {
            asset = playlistLoader.makeAsset()
        } else {
            asset = AVURLAsset(url: resolvedURL)
        }
        diag(.assetCreated, [
            PlayerDiagnostics.field("kind", streamKind.rawValue),
            PlayerDiagnostics.field("chapters", item.chapters?.count ?? 0),
            PlayerDiagnostics.field("pinnedMasterWithImageStream", playlistLoader != nil)
        ])
        let playerItem = AVPlayerItem(asset: asset, automaticallyLoadedAssetKeys: ["playable", "duration"])

        if let chapters = item.chapters, !chapters.isEmpty,
           let runTimeTicks = item.runTimeTicks {
            let duration = Double(runTimeTicks) / 10_000_000.0
            setupChapterMarkers(on: playerItem, chapters: chapters, duration: duration)
        }

        makePlayerAndObservers(for: playerItem)
        if activeCapIsUnmeasuredDefault {
            watchForMeasuredBandwidth(generation: PlaybackGeneration(itemID: item.id, attempt: playbackAttempt))
        }
    }

    /// The in-memory master to play instead of the pinned media playlist, so
    /// the HDR stream-copy path keeps its scrub thumbnails (#449).
    ///
    /// tvOS only. `AVPlayerViewController` there draws scrub previews from the
    /// master's `#EXT-X-IMAGE-STREAM-INF` and offers no other way to supply
    /// them. iOS keeps the plain media-playlist pin: an AirPlay sender hands
    /// the asset URL to the receiver, which cannot reach this process's
    /// resource loader, so a private-scheme URL would not play there at all.
    nonisolated static func pinnedPlaylistLoader(for playlist: String?) -> HLSPlaylistResourceLoader? {
        #if os(tvOS)
        return playlist.flatMap { HLSPlaylistResourceLoader(playlist: $0) }
        #else
        return nil
        #endif
    }

    /// The track request to send again when the response's source resolves
    /// the viewer's choice differently from what was sent; nil otherwise.
    private func resolvedTrackRetry(
        sent: StreamTrackRequest, source: MediaSourceInfo?, engine: PlaybackEngineKind, mayDirectPlay: Bool
    ) -> StreamTrackRequest? {
        guard let source else { return nil }
        let resolved = engineTrackRequest(
            trackRequest(mediaSourceId: source.id, streams: source.mediaStreams ?? [], source: source),
            engine: engine, mayDirectPlay: mayDirectPlay
        )
        let needsRetry = PlaybackSelection.needsTrackRetry(
            sent: sent,
            resolved: resolved,
            serverAudioStreamIndex: source.defaultAudioStreamIndex,
            sourceIdentifiesStreams: client.kind != .plex
        )
        return needsRetry ? resolved : nil
    }

    /// The tracks the stream really carries. A server that reports what it
    /// applied (Plex, whose track pick can be refused) wins over the
    /// request; Jellyfin always honours the request, so it stands.
    static func appliedTracks(requested: StreamTrackRequest, source: MediaSourceInfo) -> StreamTrackRequest {
        guard let subtitle = source.appliedSubtitleStreamIndex else { return requested }
        var applied = requested
        applied.audioStreamIndex = source.defaultAudioStreamIndex
        applied.subtitleStreamIndex = subtitle
        return applied
    }

    /// The audio and subtitle streams this session wants from the server,
    /// resolved against `streams` (#590, #595).
    func trackRequest(mediaSourceId: String, streams: [MediaStream], source: MediaSourceInfo? = nil) -> StreamTrackRequest {
        var request = PlaybackSelection.streamTrackRequest(
            mediaSourceId: mediaSourceId,
            streams: streams,
            audio: sessionAudioPreference.map {
                PlaybackSelection.AudioIntent(language: $0.language, displayName: $0.displayName)
            },
            preferredAudioLanguage: playbackSettings.preferredAudioLanguage,
            subtitle: sessionSubtitlePreference.map {
                PlaybackSelection.SubtitleIntent(
                    language: $0.language,
                    displayTitle: $0.displayTitle,
                    isExternal: $0.isExternal
                )
            },
            burnsIn: subtitleTravelsInStream
        )
        if let index = preferredInStreamTextSubtitle(
            in: streams,
            audioStreamIndex: request.audioStreamIndex ?? source?.defaultAudioStreamIndex
        ) {
            request.subtitleStreamIndex = index
        }
        request.clearsStoredSubtitle = clearsStoredSubtitle
        return request
    }

    /// Plex only: with subtitles on and no pick this session, the Settings
    /// preference may land on an embedded text track, which only the stream
    /// can carry (a segmented WebVTT rendition, no re-encode). It is asked for
    /// in the first request, so "subtitles on" holds without a rebuild;
    /// `applyPreferredSubtitles` then selects it. Never a burn-in, and never
    /// on Jellyfin (its text tracks are sideloaded VTT). The audio-language
    /// hint matches `playingAudioLanguageHint` (the requested audio stream,
    /// else the source's default, else the first, as `activeAudioStreamIndex`
    /// resolves it), so both picks land on the same forced track.
    private func preferredInStreamTextSubtitle(in streams: [MediaStream], audioStreamIndex: Int?) -> Int? {
        let audio = streams.filter { $0.type == "Audio" }
        let audioLanguage = (audio.first { $0.index == audioStreamIndex } ?? audio.first)?.language
        guard client.kind == .plex, sessionSubtitlePreference == nil, playbackSettings.subtitlesEnabled,
              let preferred = PlaybackSelection.preferredSubtitleStream(
                from: streams.filter { $0.type == "Subtitle" },
                preferredLanguage: playbackSettings.preferredSubtitleLanguage,
                subtitlesEnabled: true,
                audioLanguage: audioLanguage,
                burnsIn: subtitleBurnsIn
              ),
              subtitleTravelsInStream(preferred) else { return nil }
        return preferred.index
    }

    /// Original quality is mpv direct play; where that can't hold (AVPlayer,
    /// a recovery rebuild) the session goes back to Auto's normal path, so
    /// nothing ever asks for an uncapped transcode.
    func leaveOriginalQuality(reason: String) {
        guard selectedQuality == .original else { return }
        diag(.qualityChange, [
            PlayerDiagnostics.field("from", QualityOption.original.rawValue),
            PlayerDiagnostics.field("to", QualityOption.auto.rawValue),
            PlayerDiagnostics.field("reason", reason)
        ])
        selectedQuality = .auto
    }

    /// The bitrate cap a request carries, and whether it plays Original
    /// (no cap at all). Otherwise: the explicit override, the session tier,
    /// then the Settings cap.
    func requestCaps(maxBitrate: Int?, maxWidth: Int?) -> (playsOriginal: Bool, bitrate: Int?) {
        if maxBitrate == nil, maxWidth == nil, selectedQuality == .original { return (true, nil) }
        return (false, PlaybackSelection.effectiveMaxBitrate(
            sessionOverride: maxBitrate ?? selectedQuality.maxBitrate,
            settingsMaxBitrate: playbackSettings.maxBitrate
        ))
    }

    func leaveOriginalQuality(unlessOn engine: PlaybackEngineKind) {
        guard engine != .mpv else { return }
        leaveOriginalQuality(reason: "engine-\(engine.rawValue)")
    }
}
