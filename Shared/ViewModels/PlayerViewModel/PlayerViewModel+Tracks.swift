import Foundation
import AVFoundation

extension PlayerViewModel {
    /// Kept synchronous at the call boundary so the five view call sites stay
    /// unchanged, but the work now spans a suspension point: the iOS 16
    /// replacement for `mediaSelectionGroup(forMediaCharacteristic:)` is the
    /// async `loadMediaSelectionGroup(for:)`, and there is no sync equivalent.
    func loadAudioTracks() {
        if usesEngineTrackSelection {
            loadEngineAudioTracks()
            return
        }
        Task { await loadAudioTracksIfCurrent() }
    }

    /// The generation guard is what the suspension makes necessary: the
    /// synchronous version could not be overtaken, this one can. Without it a
    /// load started for the previous episode could resolve after the next one
    /// began and publish that episode's tracks -- the same staleness the other
    /// async audio paths here already guard against.
    private func loadAudioTracksIfCurrent() async {
        if usesServerSideAudioSelection {
            loadServerSideAudioTracks()
            return
        }
        guard let playerItem = player?.currentItem, let itemID = currentItem?.id else { return }
        let generation = PlaybackGeneration(itemID: itemID, attempt: playbackAttempt)

        guard let audioGroup = try? await playerItem.asset.loadMediaSelectionGroup(for: .audible) else {
            guard isCurrentPlaybackGeneration(generation) else { return }
            audioTracks = []
            return
        }
        guard isCurrentPlaybackGeneration(generation) else { return }

        let options = audioGroup.options
        var tracks: [AudioTrackOption] = []
        for (index, option) in options.enumerated() {
            let locale = option.locale
            let displayName = option.displayName
            let langCode = locale?.language.languageCode?.identifier

            tracks.append(AudioTrackOption(
                id: "\(index)",
                displayName: displayName,
                languageCode: langCode,
                index: index
            ))
        }

        let details = AudioTrackLabels.details(
            for: options,
            sourceStreams: currentMediaSource?.audioStreams ?? []
        )
        audioTracks = AudioTrackLabels.labelled(tracks, details: details)

        if let currentSelection = playerItem.currentMediaSelection.selectedMediaOption(in: audioGroup),
           let currentIndex = options.firstIndex(of: currentSelection) {
            selectedAudioTrackId = "\(currentIndex)"
        }
    }

    /// Synchronous at the call boundary for the same reason as
    /// `loadAudioTracks()` -- both view call sites are sync closures (a
    /// `UIAction` handler on tvOS, a `Button` action on mobile).
    func selectAudioTrack(_ track: AudioTrackOption) {
        if usesEngineTrackSelection {
            selectEngineAudio(track)
        } else if usesServerSideAudioSelection {
            Task { await changeAudioStream(to: track) }
        } else {
            Task { await selectAudioTrackIfCurrent(track) }
        }
    }

    // MARK: - Server-side audio selection (#590)

    /// A transcode or remux carries ONE audio track, mapped by the server
    /// (`-map 0:N`), so AVPlayer has nothing to choose between: the menu has
    /// to list the source's streams and a pick has to renegotiate the stream.
    /// Direct play and downloads keep AVPlayer's own media selection.
    var usesServerSideAudioSelection: Bool {
        !isOfflinePlayback && currentMediaSource?.transcodingUrl?.isEmpty == false
    }

    /// The audio stream the current transcode was built with.
    var activeAudioStreamIndex: Int? {
        activeTrackRequest?.audioStreamIndex
            ?? currentMediaSource?.defaultAudioStreamIndex
            ?? currentMediaSource?.audioStreams.first?.index
    }

    /// The image subtitle burned into the current stream, if any (#595).
    var burnedInSubtitleIndex: Int? {
        guard !isOfflinePlayback, let request = activeTrackRequest, request.carriesSubtitleInStream else { return nil }
        return request.subtitleStreamIndex
    }

    private func loadServerSideAudioTracks() {
        audioTracks = sourceAudioTrackOptions()
        selectedAudioTrackId = activeAudioStreamIndex.map { "\($0)" }
    }

    /// The source's audio streams as menu options (ids are stream indexes),
    /// for a transcode and for an engine that plays the file itself.
    func sourceAudioTrackOptions() -> [AudioTrackOption] {
        let streams = (currentMediaSource?.audioStreams ?? []).filter { $0.index != nil }
        let tracks = streams.map { stream in
            AudioTrackOption(
                id: "\(stream.index ?? 0)",
                displayName: PlaybackSelection.audioDisplayName(for: stream),
                languageCode: stream.language,
                index: stream.index ?? 0
            )
        }
        return AudioTrackLabels.labelled(tracks, details: streams.map(AudioTrackLabels.details(for:)))
    }

    /// Switches the audio stream of a transcode: records the pick as the
    /// session's audio intent and rebuilds the stream through the same path a
    /// quality change uses, which resolves the intent to an `AudioStreamIndex`
    /// and resumes at the current position.
    private func changeAudioStream(to track: AudioTrackOption) async {
        guard track.index != activeAudioStreamIndex, !transitionState.isTransitioning else { return }
        let previous = sessionAudioPreference
        sessionAudioPreference = AudioPreference(language: track.languageCode, displayName: track.displayName)
        if await !rebuildStream(for: .audio(name: track.displayName)) {
            sessionAudioPreference = previous
        }
    }

    /// Ordering is deliberately identical to the previous synchronous version:
    /// `selectedAudioTrackId` and the session preference are only written after
    /// the selection actually succeeds, so a failed lookup still leaves the
    /// menu checkmark on the track that is really playing.
    private func selectAudioTrackIfCurrent(_ track: AudioTrackOption) async {
        guard let playerItem = player?.currentItem, let itemID = currentItem?.id else { return }
        let generation = PlaybackGeneration(itemID: itemID, attempt: playbackAttempt)

        guard let audioGroup = try? await playerItem.asset.loadMediaSelectionGroup(for: .audible),
              isCurrentPlaybackGeneration(generation),
              track.index < audioGroup.options.count else { return }

        let option = audioGroup.options[track.index]
        playerItem.select(option, in: audioGroup)
        knownAudioOption = track.index
        selectedAudioTrackId = track.id
        sessionAudioPreference = audioPreference(forOption: track.index, in: audioGroup.options)
    }

    /// What AVPlayer has selected, told on every change and once the item is
    /// ready. The first answer is what the item starts on; after that, one
    /// this app didn't select was picked in Apple's own Audio tab, and is the
    /// session's pick like any other: the next stream keeps it.
    func notePlayerAudioSelection(on item: AVPlayerItem, generation: PlaybackGeneration) async {
        guard !usesServerSideAudioSelection,
              let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
              isCurrentPlaybackGeneration(generation), player?.currentItem === item,
              let option = item.currentMediaSelection.selectedMediaOption(in: group),
              let index = group.options.firstIndex(of: option), index != knownAudioOption else { return }
        let isPick = knownAudioOption != nil
        knownAudioOption = index
        guard isPick else { return }
        selectedAudioTrackId = "\(index)"
        sessionAudioPreference = audioPreference(forOption: index, in: group.options)
    }

    /// An AVPlayer option as a pick to remember. Named as the server names
    /// the stream when the two lists are the same tracks: AVFoundation calls
    /// a main mix and its commentary both "English", and the server would be
    /// asked for the wrong one.
    private func audioPreference(forOption index: Int, in options: [AVMediaSelectionOption]) -> AudioPreference {
        let language = options[index].locale?.language.languageCode?.identifier
        guard let stream = sourceAudioStreams(matching: options)?[index] else {
            return AudioPreference(language: language, displayName: options[index].displayName)
        }
        return AudioPreference(language: stream.language ?? language, displayName: PlaybackSelection.audioDisplayName(for: stream))
    }

    /// The source's audio streams, when they are evidently `options` in the
    /// same order.
    private func sourceAudioStreams(matching options: [AVMediaSelectionOption]) -> [MediaStream]? {
        let streams = currentMediaSource?.audioStreams ?? []
        let languages = options.map { $0.locale?.language.languageCode?.identifier }
        return AudioTrackLabels.streamsMatch(streams, languages: languages) ? streams : nil
    }

    /// Re-applies the session's audio pick to a rebuilt player or a new episode.
    /// Returns false when there is no pick or nothing matches, so the caller can
    /// fall back to the Settings preference.
    @discardableResult
    func applySessionAudioPreference(expectedGeneration: PlaybackGeneration? = nil) async -> Bool {
        // On a transcode the request already carried the choice (session pick
        // or Settings language); there is nothing left to select client-side.
        if usesServerSideAudioSelection {
            loadServerSideAudioTracks()
            return true
        }
        guard let preference = sessionAudioPreference,
              let playerItem = player?.currentItem,
              let audioGroup = try? await playerItem.asset.loadMediaSelectionGroup(for: .audible)
        else { return false }
        guard expectedGeneration.map(isCurrentPlaybackGeneration) ?? true else { return false }

        // Prefer an exact name match (the server's name for the track, then
        // AVFoundation's), then fall back to language: the
        // same tiering the subtitle path uses, so "Japanese [5.1]" still
        // resolves to "Japanese" on a source that labels it differently.
        let byName = sourceAudioStreams(matching: audioGroup.options)?
            .firstIndex { PlaybackSelection.audioDisplayName(for: $0) == preference.displayName }
            ?? audioGroup.options.firstIndex { $0.displayName == preference.displayName }
        let byLanguage = preference.language.flatMap { language in
            // languagesMatch, not ==: a pick made on a transcode records the
            // stream's three-letter code, AVFoundation reports two-letter.
            audioGroup.options.firstIndex {
                PlaybackSelection.languagesMatch($0.locale?.language.languageCode?.identifier, language)
            }
        }
        guard let index = byName ?? byLanguage else { return false }

        playerItem.select(audioGroup.options[index], in: audioGroup)
        knownAudioOption = index
        selectedAudioTrackId = "\(index)"
        return true
    }

    // MARK: - Settings-based track preferences

    /// Applies the Settings-preferred audio/subtitle languages when playback
    /// starts. Selections made later in the player UI naturally override
    /// these because they happen afterwards.
    func applyPreferredTracks() async {
        // A pick made in the player this session beats the Settings default,
        // mirroring how subtitles behave just below.
        if await !applySessionAudioPreference() {
            await applyPreferredAudioLanguage()
        }
        // The session's subtitle intent (a selection made in the player,
        // e.g. during the previous episode) wins over the Settings-based
        // preference — subtitles stay on until manually turned off.
        if !applySessionSubtitlePreference() {
            applyPreferredSubtitles(audioLanguage: await selectedAudioLanguage())
        }
    }

    /// A download's subtitles: the session's pick, else the Settings
    /// preference, against the downloaded tracks (#821).
    func applyOfflineSubtitleChoice() {
        if !applySessionSubtitlePreference() {
            applyPreferredSubtitles()
        }
    }

    /// The language of the audio that is playing, best answer available
    /// without waiting: the stream a transcode was built with, else the
    /// source's default audio stream (what AVPlayer starts on for direct
    /// play). Picks forced subtitles when nothing else asks for subtitles.
    var playingAudioLanguageHint: String? {
        guard let source = currentMediaSource else { return nil }
        let streams = source.audioStreams
        if let index = activeAudioStreamIndex, let stream = streams.first(where: { $0.index == index }) {
            return stream.language
        }
        return streams.first?.language
    }

    /// The language AVPlayer actually selected, for direct play, where the
    /// Settings preference may have switched away from the default track.
    private func selectedAudioLanguage() async -> String? {
        guard !usesServerSideAudioSelection,
              let playerItem = player?.currentItem,
              let group = try? await playerItem.asset.loadMediaSelectionGroup(for: .audible),
              let option = playerItem.currentMediaSelection.selectedMediaOption(in: group),
              let code = option.locale?.language.languageCode?.identifier ?? option.extendedLanguageTag
        else { return playingAudioLanguageHint }
        return code
    }

    /// Re-applies the session's subtitle intent against the current media
    /// source. Returns false when there is no intent or no matching stream,
    /// so callers can fall back to the Settings-based preference.
    @discardableResult
    func applySessionSubtitlePreference() -> Bool {
        guard let preference = sessionSubtitlePreference,
              let stream = PlaybackSelection.matchingSubtitleStream(
                in: availableSubtitleStreams,
                language: preference.language,
                displayTitle: preference.displayTitle,
                // Every downloaded track is a sidecar file, whatever the pick
                // was when it streamed.
                isExternal: isOfflinePlayback || preference.isExternal
              ) else { return false }

        selectSubtitleTrack(Self.subtitleTrackOption(for: stream), isUserSelection: false)
        return true
    }

    func applyPreferredAudioLanguage(expectedGeneration: PlaybackGeneration? = nil) async {
        let preferred = playbackSettings.preferredAudioLanguage
        guard !usesServerSideAudioSelection, !preferred.isEmpty, let playerItem = player?.currentItem else { return }

        // appliesMediaSelectionCriteriaAutomatically is false, so the default
        // track plays unless we pick one explicitly.
        guard let audioGroup = try? await playerItem.asset.loadMediaSelectionGroup(for: .audible) else { return }
        guard expectedGeneration.map(isCurrentPlaybackGeneration) ?? true else { return }

        let codes = audioGroup.options.map { $0.locale?.language.languageCode?.identifier }
        if let index = PlaybackSelection.preferredAudioOptionIndex(languageCodes: codes, preferredLanguage: preferred) {
            playerItem.select(audioGroup.options[index], in: audioGroup)
            knownAudioOption = index
            selectedAudioTrackId = "\(index)"
        }
    }

    /// `audioLanguage` decides which forced track (if any) shows when
    /// subtitles are off or nothing matches the preference; nil uses
    /// `playingAudioLanguageHint`.
    func applyPreferredSubtitles(audioLanguage: String? = nil) {
        guard let stream = PlaybackSelection.preferredSubtitleStream(
                from: availableSubtitleStreams,
                preferredLanguage: playbackSettings.preferredSubtitleLanguage,
                subtitlesEnabled: playbackSettings.subtitlesEnabled,
                audioLanguage: audioLanguage ?? playingAudioLanguageHint,
                // A preference never starts a burn-in or a stream rebuild, so
                // it never lands on a track only the stream can carry (on
                // Plex, embedded text too: it would fail to load), unless the
                // stream already carries it (Plex's first request asked for
                // the preferred embedded text track). An engine playing the
                // file shows every track itself, image ones included.
                burnsIn: { [self] stream in
                    !usesEngineTrackSelection && subtitleTravelsInStream(stream) && !streamAlreadyCarries(stream)
                }
              ) else { return }

        selectSubtitleTrack(Self.subtitleTrackOption(for: stream), isUserSelection: false)
    }

    /// The subtitle streams a choice can land on: the server's for a stream,
    /// the downloaded VTT files for a local file (#821). Offline playback has
    /// no media source, so the choice used to find nothing and every
    /// download started with subtitles off.
    var availableSubtitleStreams: [MediaStream] {
        guard isOfflinePlayback else { return currentMediaSource?.subtitleStreams ?? [] }
        return offlineSubtitles.map { subtitle in
            MediaStream(
                type: "Subtitle", codec: "webvtt", language: subtitle.language, displayTitle: subtitle.displayTitle,
                title: nil, height: nil, width: nil, channels: nil, index: subtitle.index, isDefault: nil,
                isExternal: true, isForced: nil, videoRangeType: nil, bitRate: nil,
                deliveryUrl: nil, deliveryMethod: nil
            )
        }
    }

    /// Builds a menu option for a Jellyfin subtitle stream using the same
    /// id/display scheme as loadSubtitleTracks(), so selections made through
    /// any path stay consistent with the subtitle menu.
    static func subtitleTrackOption(for stream: MediaStream) -> SubtitleTrackOption {
        SubtitleTrackOption(
            id: "\(stream.index ?? 0)",
            displayName: PlaybackSelection.subtitleDisplayName(for: stream),
            languageCode: stream.language,
            index: stream.index ?? 0,
            isOffOption: false,
            isExternal: stream.isExternal ?? false
        )
    }

    static var subtitleOffOption: SubtitleTrackOption {
        SubtitleTrackOption(
            id: "off",
            displayName: String(localized: "Off", comment: "subtitles off"),
            languageCode: nil,
            index: -1,
            isOffOption: true
        )
    }

    func loadSubtitleTracks() {
        if usesEngineTrackSelection {
            loadEngineSubtitleTracks()
            return
        }
        // "Off" first.
        var tracks: [SubtitleTrackOption] = [Self.subtitleOffOption]

        // Offline playback has no media source, so the downloaded files are the
        // only thing that can populate this menu.
        if isOfflinePlayback {
            for subtitle in offlineSubtitles {
                tracks.append(SubtitleTrackOption(
                    id: "\(subtitle.index)",
                    displayName: subtitle.displayTitle,
                    languageCode: subtitle.language,
                    index: subtitle.index,
                    isOffOption: false,
                    isExternal: true
                ))
            }
        } else if let mediaSource = currentMediaSource {
            let subtitleStreams = mediaSource.subtitleStreams
            for stream in subtitleStreams {
                tracks.append(SubtitleTrackOption(
                    id: "\(stream.index ?? 0)",
                    displayName: PlaybackSelection.subtitleDisplayName(for: stream),
                    languageCode: stream.language,
                    index: stream.index ?? 0,
                    isOffOption: false,
                    isExternal: stream.isExternal ?? false
                ))
            }
        }

        subtitleTracks = tracks
        // Keep a still-valid selection (e.g. the Settings-based pre-selection
        // applied when playback started) — this runs from the player UI's
        // onAppear and used to unconditionally reset the menu to "Off" even
        // while subtitles were showing.
        if !tracks.contains(where: { $0.id == selectedSubtitleTrackId }) {
            selectedSubtitleTrackId = "off"
        }
    }

    /// Selects a subtitle track. `isUserSelection` distinguishes a manual
    /// pick in the player UI (persisted as the user's preference) from the
    /// automatic re-application paths (Settings preference, quality change,
    /// next episode), which must not overwrite the stored preference.
    func selectSubtitleTrack(_ track: SubtitleTrackOption, isUserSelection: Bool = true) {
        if usesEngineTrackSelection {
            applyEngineSubtitle(track, isUserSelection: isUserSelection)
            return
        }
        // A newer selection supersedes any in-flight subtitle load — racing
        // loads used to call startTracking against a stale player.
        subtitleLoadTask?.cancel()

        if track.isOffOption {
            if isUserSelection {
                // Manual "Off" — same persistence semantics as the views
                // that call disableSubtitles() directly.
                disableSubtitles()
            } else {
                selectedSubtitleTrackId = "off"
                subtitleManager.clear()
            }
            return
        }

        // An image subtitle (PGS, VobSub) has no text form: the only way to
        // show it is for the server to burn it into the video, which means a
        // new stream (#595). Selecting one used to move the checkmark and
        // render nothing.
        let needsBurnIn = isInStreamSubtitleTrack(track)
        let needsRebuild = needsBurnIn ? burnedInSubtitleIndex != track.index : burnedInSubtitleIndex != nil
        if needsRebuild {
            // A rebuild cannot start while another transition holds the
            // player; ignore the pick rather than record an intent the stream
            // does not match. Automatic re-applies never start a burn-in:
            // setupPlayer has already asked for whatever the session wanted.
            guard isUserSelection, !transitionState.isTransitioning else { return }
        }

        selectedSubtitleTrackId = track.id

        if isUserSelection {
            // Remember the session's subtitle intent by content so it
            // survives quality changes and episode transitions (stream
            // indexes don't). Only manual picks may write this — automatic
            // re-applies can resolve via a weaker fallback tier (e.g.
            // embedded "English" for an external "English (SDH)" pick), and
            // storing that match would permanently degrade the intent.
            sessionSubtitlePreference = SubtitlePreference(
                language: track.languageCode,
                displayTitle: track.displayName,
                isExternal: track.isExternal
            )
            // "On stays on until I turn it off" — persist the manual choice
            // across app launches too.
            playbackSettings.subtitlesEnabled = true
            if let language = track.languageCode, !language.isEmpty {
                playbackSettings.preferredSubtitleLanguage = language
            }
        }

        if needsRebuild {
            let change: StreamChange = needsBurnIn ? inStreamChange(for: track) : subtitleRemovalChange()
            Task { await rebuildStream(for: change) }
            return
        }
        if needsBurnIn {
            showInStreamSubtitle(track)
            return
        }
        loadSubtitleOverlay(track)
    }

    /// A sideloaded text track: fetched and drawn by the overlay. An engine
    /// on a transcode (it can't carry the track) follows the engine's clock.
    private func loadSubtitleOverlay(_ track: SubtitleTrackOption) {
        if engine != nil {
            loadEngineSubtitleOverlay(track)
            return
        }
        guard let item = currentItem, let player = player else { return }

        // Load and display subtitles via our custom overlay. Capture the
        // player at creation: by the time the load finishes the player
        // may have been rebuilt (quality change / next episode), and
        // tracking a stale player would leave a live observer on it.
        let capturedPlayer = player
        subtitleLoadTask = Task {
            let loaded: Bool
            if isOfflinePlayback,
               let downloaded = offlineSubtitles.first(where: { $0.index == track.index }) {
                loaded = await subtitleManager.loadSubtitles(fileURL: downloaded.fileURL)
            } else {
                loaded = await subtitleManager.loadSubtitles(
                    itemId: item.id,
                    subtitleIndex: track.index,
                    mediaSourceId: currentMediaSource?.id,
                    serverID: serverID
                )
            }
            guard !Task.isCancelled, self.player === capturedPlayer else { return }
            guard loaded else {
                // Say so, and take the checkmark off a track that is not
                // showing. The saved preference is left alone: the next item
                // may well have a track that loads.
                if selectedSubtitleTrackId == track.id { selectedSubtitleTrackId = "off" }
                showPlaybackNotice(String(localized: "Couldn't load subtitles: \(track.displayName)"))
                return
            }
            subtitleManager.startTracking(player: capturedPlayer)
        }
    }

    /// Turns subtitles off through the same path as selecting the "Off" track
    /// option: sets the "off" sentinel AND clears the subtitle overlay. Views
    /// must use this instead of mutating `selectedSubtitleTrackId` directly,
    /// which would leave the current subtitles on screen.
    ///
    /// This is the ONLY place (besides stop()) that drops the session
    /// subtitle intent, and it persists the "off" choice — subtitles stay
    /// off across episodes and app launches until re-enabled.
    func disableSubtitles() {
        if usesEngineTrackSelection {
            selectEngineSubtitle(nil)
            return
        }
        // A burned-in subtitle is part of the picture: turning it off means a
        // new stream, which cannot start while another transition is running.
        let removesBurnIn = burnedInSubtitleIndex != nil
        if removesBurnIn, transitionState.isTransitioning { return }
        subtitleLoadTask?.cancel()
        selectedSubtitleTrackId = "off"
        subtitleManager.clear()
        sessionSubtitlePreference = nil
        playbackSettings.subtitlesEnabled = false
        if removesBurnIn {
            let change = subtitleRemovalChange()
            Task { await rebuildStream(for: change) }
        }
    }

    /// Whether a menu entry is shown by putting it in the stream (asked for
    /// in the request, so picking it rebuilds the stream). Downloads only
    /// ever carry text subtitles (as .vtt files).
    private func isInStreamSubtitleTrack(_ track: SubtitleTrackOption) -> Bool {
        stream(for: track).map(subtitleTravelsInStream) ?? false
    }

    /// The rebuild that puts `track` in the stream: burned into the picture,
    /// or (Plex text) carried as its own WebVTT rendition.
    func inStreamChange(for track: SubtitleTrackOption) -> StreamChange {
        isBurnedInSubtitleTrack(track) ? .burnInSubtitle(name: track.displayName) : .streamSubtitle(name: track.displayName)
    }

    /// The rebuild that takes the stream's subtitle out: a burn-in, or
    /// (Plex text) a WebVTT rendition.
    func subtitleRemovalChange() -> StreamChange {
        let carried = currentMediaSource?.subtitleStreams.first { $0.index == burnedInSubtitleIndex }
        return carried.map(subtitleBurnsIn) == false ? .removeStreamSubtitle : .removeBurnedInSubtitle
    }

    private func isBurnedInSubtitleTrack(_ track: SubtitleTrackOption) -> Bool {
        stream(for: track).map(subtitleBurnsIn) ?? false
    }

    private func stream(for track: SubtitleTrackOption) -> MediaStream? {
        guard !isOfflinePlayback else { return nil }
        return currentMediaSource?.subtitleStreams.first { $0.index == track.index }
    }

    /// Whether this server shows `stream` inside the stream rather than as a
    /// sideloaded file: what it burns in, and on Plex every embedded text
    /// track too (Plex can't hand one out as a file; its transcoder sends it
    /// as a WebVTT rendition in the HLS playlist).
    func subtitleTravelsInStream(_ stream: MediaStream) -> Bool {
        subtitleBurnsIn(stream) || (client.kind == .plex && stream.isExternal != true)
    }

    /// A track the stream already carries: burned into the picture, or
    /// (Plex) a WebVTT rendition in the HLS playlist, which AVPlayer shows
    /// once selected. There is no overlay to load either way.
    private func showInStreamSubtitle(_ track: SubtitleTrackOption) {
        subtitleManager.clear()
        if !isBurnedInSubtitleTrack(track) {
            Task { await selectInStreamTextSubtitle(track) }
        }
    }

    /// Plex, or an AirPlay receiver: the stream was asked for this track already (the Settings
    /// preference in the first request), so picking it needs no rebuild.
    private func streamAlreadyCarries(_ stream: MediaStream) -> Bool {
        (client.kind == .plex || receiver.stream != nil) && stream.index != nil && stream.index == activeTrackRequest?.subtitleStreamIndex
    }

    /// A download's subtitles come from the files beside it. Where one was
    /// taken from inside the video, that track would show as well.
    func turnOffTracksInside(_ playerItem: AVPlayerItem) async {
        guard isOfflinePlayback, offlineSubtitles.contains(where: \.isFromInsideTheVideo),
              let group = try? await playerItem.asset.loadMediaSelectionGroup(for: .legible) else { return }
        playerItem.select(nil, in: group)
    }

    /// Selects the stream's own text rendition (Plex's segmented WebVTT).
    /// Automatic media selection is off for this player, so nothing shows
    /// until it is chosen explicitly.
    ///
    /// Only subtitle renditions are candidates (plus, for a CEA-608/708
    /// track, the caption option that carries it). AVFoundation adds a
    /// closed-caption option (no language) to every HLS legible group whose
    /// variants don't say `CLOSED-CAPTIONS=NONE`, and with no language match
    /// that lone "full track" used to be picked: captions that don't exist
    /// were selected, nothing showed and nothing said so (task 20, on a real
    /// Apple TV). Every failure now shows the same notice as a sidecar that
    /// doesn't load; only a newer pick or a newer stream (which own the menu
    /// now) ends it quietly.
    func selectInStreamTextSubtitle(_ track: SubtitleTrackOption) async {
        if engine != nil {
            selectEngineInStreamSubtitle(track)
            return
        }
        guard let playerItem = player?.currentItem, let itemID = currentItem?.id else { return }
        let generation = PlaybackGeneration(itemID: itemID, attempt: playbackAttempt)
        let group = try? await playerItem.asset.loadMediaSelectionGroup(for: .legible)
        guard isCurrentPlaybackGeneration(generation), selectedSubtitleTrackId == track.id,
              player?.currentItem === playerItem else { return }
        let options = group?.options ?? []
        // A real CEA-608/708 track rides in the video: the caption option is
        // the only way to show it, so for that codec it stays a candidate.
        let wantsCaptions = stream(for: track).map { Self.isClosedCaptionCodec($0.codec) } ?? false
        let subtitles = options.filter { $0.mediaType == .subtitle || (wantsCaptions && $0.mediaType == .closedCaption) }
        let candidates = subtitles.map { option in
            PlaybackSelection.LegibleCandidate(
                language: option.locale?.language.languageCode?.identifier ?? option.extendedLanguageTag,
                isForcedOnly: option.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
            )
        }
        guard let group, let index = PlaybackSelection.inStreamLegibleOptionIndex(candidates, language: track.languageCode) else {
            failInStreamSubtitle(track, reason: subtitles.isEmpty ? "no-subtitle-rendition" : "no-matching-rendition", options: options.count)
            return
        }
        let pending = PendingInStreamSubtitle(
            item: playerItem, group: group, option: subtitles[index], track: track, optionCount: options.count
        )
        // AVPlayer drops a legible selection made before the item is ready
        // to play, though it reads back as applied: on a real Apple TV a pick
        // made ~0.6 s early (every mid-play pick: the stream is rebuilt) never
        // loaded its rendition. Until then the choice waits for the item's
        // readyToPlay (`applyPendingInStreamSubtitle`).
        guard playerItem.status == .readyToPlay else {
            pendingInStreamSubtitle = pending
            diag(.tracks, [
                PlayerDiagnostics.field("phase", "in-stream-subtitle"),
                PlayerDiagnostics.field("outcome", "waiting-for-ready"),
                PlayerDiagnostics.field("legibleOptions", options.count)
            ])
            return
        }
        apply(pending)
    }

    /// The item status observer's readyToPlay: selects a rendition chosen
    /// while `item` was loading, if it is still the item playing and the
    /// track is still the pick.
    func applyPendingInStreamSubtitle(on item: AVPlayerItem) {
        guard let pending = pendingInStreamSubtitle, pending.item === item else { return }
        pendingInStreamSubtitle = nil
        guard player?.currentItem === item, selectedSubtitleTrackId == pending.track.id else { return }
        apply(pending)
    }

    private func apply(_ pending: PendingInStreamSubtitle) {
        pending.item.select(pending.option, in: pending.group)
        guard pending.item.currentMediaSelection.selectedMediaOption(in: pending.group) == pending.option else {
            failInStreamSubtitle(pending.track, reason: "selection-not-applied", options: pending.optionCount)
            return
        }
        diag(.tracks, [
            PlayerDiagnostics.field("phase", "in-stream-subtitle"),
            PlayerDiagnostics.field("outcome", "selected"),
            PlayerDiagnostics.field("legibleOptions", pending.optionCount)
        ])
    }

    /// Closed captions carried in the video (CEA-608/708), as Plex and
    /// Jellyfin name the codec.
    static func isClosedCaptionCodec(_ codec: String?) -> Bool {
        let normalized = (codec ?? "").lowercased().replacingOccurrences(of: "_", with: "")
        return ["eia608", "eia708", "cea608", "cea708"].contains(normalized)
    }

    func failInStreamSubtitle(_ track: SubtitleTrackOption, reason: String, options: Int) {
        diag(.tracks, [
            PlayerDiagnostics.field("phase", "in-stream-subtitle"),
            PlayerDiagnostics.field("outcome", reason),
            PlayerDiagnostics.field("legibleOptions", options)
        ])
        if selectedSubtitleTrackId == track.id { selectedSubtitleTrackId = "off" }
        showPlaybackNotice(String(localized: "Couldn't load subtitles: \(track.displayName)"))
    }

    /// Whether this server can show `stream` only burned into the picture.
    /// Jellyfin: image formats (it converts every text format, ASS included,
    /// to VTT). Plex: image formats and styled ASS/SSA (`PlexClient.burnsIn`).
    /// An AirPlay receiver shows nothing but the picture, so there every
    /// track is.
    func subtitleBurnsIn(_ stream: MediaStream) -> Bool {
        receiver.stream != nil || hasNoTextForm(stream)
    }

    func hasNoTextForm(_ stream: MediaStream) -> Bool {
        client.kind == .plex ? PlexClient.burnsIn(stream) : PlaybackSelection.isImageSubtitle(stream)
    }

    func loadAllTracks() {
        loadAudioTracks()
        loadSubtitleTracks()
    }
}

/// A stream rendition chosen for `track` while `item` was still loading.
struct PendingInStreamSubtitle {
    let item: AVPlayerItem
    let group: AVMediaSelectionGroup
    let option: AVMediaSelectionOption
    let track: SubtitleTrackOption
    let optionCount: Int
}
