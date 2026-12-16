import Combine
import Foundation

/// Audio and subtitle picks while an engine (mpv) plays the file itself.
///
/// The menus list the source's streams exactly as the server-side lists do
/// (ids are stream index strings), a pick maps to the engine's track id
/// through `EngineTrackMap`, and every pick is remembered as the session's
/// intent (so `PlaybackTrackMemory`, the next episode and the next
/// PlaybackInfo carry it, as today) and handed to the server's track store.
/// On a server transcode the stream carries one audio track, so the existing
/// renegotiation runs instead (`usesEngineTrackSelection` is false).
extension PlayerViewModel {
    /// An engine plays the source file itself (direct play), so it holds
    /// every track and switches between them without a new stream.
    var usesEngineTrackSelection: Bool {
        engine != nil && currentMediaSource?.transcodingUrl?.isEmpty != false
    }

    /// Server stream index to engine track id for what the engine lists now.
    /// External subtitles take part in the order they were added to it.
    private var engineTrackMap: EngineTrackMap? {
        guard let engine, let streams = currentMediaSource?.mediaStreams else { return nil }
        let added = engineAddedSubtitleStreams.compactMap { index in
            streams.first { $0.index == index && $0.isExternal == true }
        }
        let state = engine.state
        return EngineTrackMap(
            streams: streams.filter { $0.isExternal != true } + added,
            tracks: state.audioTracks + state.subtitleTracks,
            // Jellyfin indexes are container positions; Plex's are stream ids.
            matchesContainerIndex: client.kind != .plex,
            containerIndexOffset: client.kind == .plex ? 0 : EngineTrackMap.containerIndexOffset(streams: streams),
            externalFilenames: engineAddedSubtitleURLs
        )
    }

    // MARK: - Menus

    func loadEngineAudioTracks() {
        audioTracks = sourceAudioTrackOptions()
        if !audioTracks.contains(where: { $0.id == selectedAudioTrackId }) {
            selectedAudioTrackId = engineSelectedStreamIndex(.audio).map { "\($0)" }
                ?? activeAudioStreamIndex.map { "\($0)" }
        }
    }

    func loadEngineSubtitleTracks() {
        let streams = (currentMediaSource?.subtitleStreams ?? []).filter { $0.index != nil }
        subtitleTracks = [Self.subtitleOffOption] + streams.map(Self.subtitleTrackOption(for:))
        if !subtitleTracks.contains(where: { $0.id == selectedSubtitleTrackId }) {
            selectedSubtitleTrackId = engineSelectedStreamIndex(.subtitle).map { "\($0)" } ?? "off"
        }
    }

    /// Ticks follow what the engine reports, for the kind whose selection
    /// changed: a pick ticks at once and the engine's answer confirms it.
    func followEngineTrackSelection(_ state: PlaybackEngineState) {
        guard usesEngineTrackSelection, !(state.audioTracks.isEmpty && state.subtitleTracks.isEmpty) else { return }
        let previous = engineLastTrackSelection
        engineLastTrackSelection = EngineTrackSelectionSnapshot(
            audio: state.selectedAudioTrackID, subtitle: state.selectedSubtitleTrackID,
            subtitleCount: state.subtitleTracks.count
        )
        let map = engineTrackMap
        if previous == nil || previous?.audio != state.selectedAudioTrackID,
           let id = state.selectedAudioTrackID, let index = map?.streamIndex(forEngineTrackID: id, kind: .audio) {
            selectedAudioTrackId = "\(index)"
        }
        if previous == nil || previous?.subtitle != state.selectedSubtitleTrackID {
            if let id = state.selectedSubtitleTrackID {
                if let index = map?.streamIndex(forEngineTrackID: id, kind: .subtitle) {
                    selectedSubtitleTrackId = "\(index)"
                }
            } else {
                selectedSubtitleTrackId = "off"
            }
        }
        if let previous, state.subtitleTracks.count > previous.subtitleCount {
            selectListedExternalPick(state, map: map)
        }
    }

    /// An added external just appeared in the list: if it is still the
    /// pick but the engine plays another track (the viewer moved away and
    /// back before it was listed), select it now.
    private func selectListedExternalPick(_ state: PlaybackEngineState, map: EngineTrackMap?) {
        guard let picked = selectedSubtitleTrackId.flatMap(Int.init), engineAddedSubtitleStreams.contains(picked),
              let id = map?.engineTrackID(forStreamIndex: picked), state.selectedSubtitleTrackID != id else { return }
        engine?.select(subtitleTrackID: id)
    }

    // MARK: - Picks

    func selectEngineAudio(_ track: AudioTrackOption) {
        let changed = track.id != selectedAudioTrackId
        selectedAudioTrackId = track.id
        sessionAudioPreference = AudioPreference(language: track.languageCode, displayName: track.displayName)
        showEngineAudio(streamIndex: track.index)
        // The same track again: the server already has it.
        if changed { storeEngineTrackPick(audio: track.index) }
    }

    /// `nil` (or the Off option) turns subtitles off.
    func selectEngineSubtitle(_ track: SubtitleTrackOption?) {
        applyEngineSubtitle(track, isUserSelection: true)
    }

    /// A manual pick (`isUserSelection`) becomes the session's intent and is
    /// stored on the server, with the same Settings side effects as today's
    /// `selectSubtitleTrack`/`disableSubtitles`. Automatic re-applies only
    /// show the track.
    func applyEngineSubtitle(_ track: SubtitleTrackOption?, isUserSelection: Bool) {
        subtitleLoadTask?.cancel()
        subtitleManager.clear()
        guard let track, !track.isOffOption else {
            selectedSubtitleTrackId = "off"
            if engineTrackPicksApplied { engine?.select(subtitleTrackID: nil) }
            if isUserSelection {
                sessionSubtitlePreference = nil
                playbackSettings.subtitlesEnabled = false
                storeEngineTrackPick(clearsSubtitle: true)
            }
            return
        }
        selectedSubtitleTrackId = track.id
        if isUserSelection {
            sessionSubtitlePreference = SubtitlePreference(
                language: track.languageCode, displayTitle: track.displayName, isExternal: track.isExternal
            )
            playbackSettings.subtitlesEnabled = true
            if let language = track.languageCode, !language.isEmpty {
                playbackSettings.preferredSubtitleLanguage = language
            }
            storeEngineTrackPick(subtitle: track.index)
        }
        showEngineSubtitle(track)
    }

    // MARK: - Track list arrival

    /// The first time this load's engine lists its tracks, the session's
    /// picks (else the Settings preferences) are applied to it. Before
    /// that there is nothing to select, and the load itself kept subtitles
    /// off when they were off (`engineSubtitlesOff`).
    ///
    /// The Audio and Subtitles menus are filled here too, on a direct play
    /// and a transcode alike: only the Apple screen's view fills them for
    /// AVPlayer, and the mpv screen has no such hook, so a direct play on
    /// mpv showed neither tab (hardware walk 2026-12-16).
    func engineTracksListed(_ state: PlaybackEngineState) {
        guard !engineTrackPicksApplied, !(state.audioTracks.isEmpty && state.subtitleTracks.isEmpty) else { return }
        engineTrackPicksApplied = true
        guard usesEngineTrackSelection else {
            loadAllTracks()
            return
        }
        applyEngineAudioPreference()
        if !applySessionSubtitlePreference() {
            applyPreferredSubtitles()
        }
        // Nothing chosen: the engine must not show a default-flagged track
        // the menu says is off.
        if selectedSubtitleTrackId == nil || selectedSubtitleTrackId == "off" {
            engine?.select(subtitleTrackID: nil)
        }
        tracksVersion &+= 1
        loadAllTracks()
    }

    /// The session's audio pick by name, then language (as
    /// `applySessionAudioPreference` matches it for AVPlayer), else the
    /// Settings language, else `activeAudioStreamIndex`. Nothing is sent
    /// when the engine already plays it.
    private func applyEngineAudioPreference() {
        let streams = (currentMediaSource?.audioStreams ?? []).filter { $0.index != nil }
        let target: MediaStream?
        if let preference = sessionAudioPreference {
            target = streams.first { PlaybackSelection.audioDisplayName(for: $0) == preference.displayName }
                ?? streams.first { PlaybackSelection.languagesMatch($0.language, preference.language) }
        } else {
            target = PlaybackSelection.preferredAudioOptionIndex(
                languageCodes: streams.map(\.language), preferredLanguage: playbackSettings.preferredAudioLanguage
            ).map { streams[$0] }
        }
        // Nothing to go by: what the load asked for, else the source's
        // default (the track the menu ticks), never mpv's own pick.
        guard let index = (target ?? streams.first { $0.index == activeAudioStreamIndex })?.index else { return }
        selectedAudioTrackId = "\(index)"
        guard engineSelectedStreamIndex(.audio) != index else { return }
        showEngineAudio(streamIndex: index)
    }

    // MARK: - Overlay on a transcode

    /// A text track while an engine plays a server transcode: the stream
    /// carries no subtitle (the engine's request never asks for one), so the
    /// overlay draws it, timed by the engine's clock. Captures the engine
    /// so a load that finishes after a rebuild tracks nothing stale.
    func loadEngineSubtitleOverlay(_ track: SubtitleTrackOption) {
        guard let engine, let item = currentItem else { return }
        let client = client
        let sourceID = currentMediaSource?.id
        subtitleLoadTask = Task {
            let request = await client.subtitleRequest(itemId: item.id, mediaSourceId: sourceID, subtitleIndex: track.index)
            let loaded = await subtitleManager.loadSubtitles(request: request, itemId: item.id, subtitleIndex: track.index)
            guard !Task.isCancelled, self.engine === engine else { return }
            guard loaded else {
                if selectedSubtitleTrackId == track.id { selectedSubtitleTrackId = "off" }
                showPlaybackNotice(String(localized: "Couldn't load subtitles: \(track.displayName)"))
                return
            }
            subtitleManager.startTracking(time: engine.statePublisher.compactMap(\.time).eraseToAnyPublisher())
        }
    }

    /// A text track the transcode carries (Plex's segmented WebVTT): the
    /// engine lists it among its subtitle tracks, which it does once the
    /// playlist is read, so the pick waits for that.
    func selectEngineInStreamSubtitle(_ track: SubtitleTrackOption) {
        engineInStreamSubtitle = track
        if let engine { applyEngineInStreamSubtitle(engine.state) }
    }

    /// Selects the waiting in-stream track once the engine lists subtitles:
    /// the rendition in the track's language, else the only one. None that
    /// fits is said, as on AVPlayer.
    func applyEngineInStreamSubtitle(_ state: PlaybackEngineState) {
        // Waits for the track list itself; a list with no subtitle track
        // means the transcode carries no rendition, which fails below.
        guard let track = engineInStreamSubtitle,
              !(state.audioTracks.isEmpty && state.subtitleTracks.isEmpty) else { return }
        engineInStreamSubtitle = nil
        guard selectedSubtitleTrackId == track.id else { return }
        let tracks = state.subtitleTracks
        let match = tracks.first { PlaybackSelection.languagesMatch($0.language, track.languageCode) }
            ?? (tracks.count == 1 ? tracks.first : nil)
        guard let match else {
            failInStreamSubtitle(
                track, reason: tracks.isEmpty ? "no-engine-rendition" : "no-matching-engine-rendition", options: tracks.count
            )
            return
        }
        engine?.select(subtitleTrackID: match.id)
    }

    // MARK: - Engine calls

    /// One line per apply (server index and the engine's `aid`, no
    /// titles), so a menu tick and the engine's track can be compared from
    /// the log. `aid=nil` means the map found no engine track for it.
    private func showEngineAudio(streamIndex: Int) {
        guard engineTrackPicksApplied else { return }
        let id = engineTrackMap?.engineTrackID(forStreamIndex: streamIndex)
        diag(.tracks, [
            PlayerDiagnostics.field("phase", "engine-audio"),
            PlayerDiagnostics.field("streamIndex", streamIndex),
            PlayerDiagnostics.field("aid", id)
        ])
        guard let id else { return }
        engine?.select(audioTrackID: id)
    }

    /// Selects the track the engine has, or adds a sideloaded one once. A
    /// pick made before the engine lists its tracks is applied on arrival
    /// (`engineTracksListed`) from the session's intent.
    private func showEngineSubtitle(_ track: SubtitleTrackOption) {
        guard engineTrackPicksApplied else { return }
        if let id = engineTrackMap?.engineTrackID(forStreamIndex: track.index) {
            engine?.select(subtitleTrackID: id)
        } else if track.isExternal, !engineAddedSubtitleStreams.contains(track.index) {
            addEngineExternalSubtitle(track)
        }
    }

    /// Fetches the authenticated request for `track` and hands its URL and
    /// headers to the engine: the token stays in a header, never the URL.
    private func addEngineExternalSubtitle(_ track: SubtitleTrackOption) {
        guard let engine, let item = currentItem else { return }
        // Claimed before the await, so a second pick can't add it twice.
        engineAddedSubtitleStreams.append(track.index)
        let client = client
        let sourceID = currentMediaSource?.id
        let generation = PlaybackGeneration(itemID: item.id, attempt: playbackAttempt)
        Task {
            let request = await client.subtitleRequest(itemId: item.id, mediaSourceId: sourceID, subtitleIndex: track.index)
            guard isCurrentPlaybackGeneration(generation), self.engine === engine else { return }
            guard let request, let url = request.url else {
                engineAddedSubtitleStreams.removeAll { $0 == track.index }
                if selectedSubtitleTrackId == track.id { selectedSubtitleTrackId = "off" }
                showPlaybackNotice(String(localized: "Couldn't load subtitles: \(track.displayName)"))
                return
            }
            engineAddedSubtitleURLs[url.absoluteString] = track.index
            engine.addExternalSubtitle(
                url: url, headers: Self.engineAuthHeaders(request.allHTTPHeaderFields ?? [:]), title: track.displayName,
                language: track.languageCode, select: selectedSubtitleTrackId == track.id
            )
        }
    }

    /// Only the credential goes to the engine: a server's other API headers
    /// (Plex's `Accept: application/json`) would ride on every media request
    /// the engine makes for the rest of the load. `Authorization` is the
    /// credential Jellyfin 12 accepts (it 401s `X-Emby-Token` on authorized
    /// routes), so a Jellyfin request built with it keeps it.
    static func engineAuthHeaders(_ headers: [String: String]) -> [String: String] {
        let auth: Set<String> = ["authorization", "x-emby-token", "x-plex-token"]
        return headers.filter { auth.contains($0.key.lowercased()) }
    }

    private func engineSelectedStreamIndex(_ kind: EngineTrack.Kind) -> Int? {
        guard let state = engine?.state,
              let id = kind == .audio ? state.selectedAudioTrackID : state.selectedSubtitleTrackID else { return nil }
        return engineTrackMap?.streamIndex(forEngineTrackID: id, kind: kind)
    }

    /// Stores the pick on the server (Plex's per-part pick; a no-op on
    /// Jellyfin). Fire and forget: `storeTrackPicks` never throws.
    private func storeEngineTrackPick(
        audio: Int? = nil, subtitle: Int = StreamTrackRequest.noSubtitle, clearsSubtitle: Bool = false
    ) {
        guard let itemID = currentItem?.id, let sourceID = currentMediaSource?.id else { return }
        let request = StreamTrackRequest(
            mediaSourceId: sourceID, audioStreamIndex: audio, subtitleStreamIndex: subtitle,
            clearsStoredSubtitle: clearsSubtitle
        )
        let client = client
        Task { await client.storeTrackPicks(request, itemId: itemID) }
    }
}

/// What the engine last reported about its audio/subtitle selection.
struct EngineTrackSelectionSnapshot: Equatable {
    let audio: Int?
    let subtitle: Int?
    let subtitleCount: Int
}
