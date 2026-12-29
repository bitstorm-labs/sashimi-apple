import Foundation

/// Downloads from a Plex server (#1221). The video is only asked for once the
/// server's owner and the viewer's Plex Pass both allow it.
struct PlexDownloadSource: DownloadSource {
    let asksFirst = true
    let client: PlexClient
    private let libraries: AskedOnce<[PlexDirectory]>
    private let plexPass: AskedOnce<PlexPass>

    var token: String { client.token }

    init(client: PlexClient, plexPass: @escaping @Sendable () async throws -> PlexPass) {
        self.client = client
        self.plexPass = AskedOnce(plexPass)
        libraries = AskedOnce { try await client.libraries() }
    }

    func video(itemID: String, quality: DownloadQuality) -> DownloadVideo {
        .afterAsking { [self] in
            do {
                return try await answer(itemID: itemID, quality: quality)
            } catch PlexError.decoding {
                // From something else than Plex, a Wi-Fi sign-in page say:
                // nobody has answered yet.
                throw await client.isThere() ? PlexError.decoding : PlexError.network
            }
        }
    }

    private func answer(itemID: String, quality: DownloadQuality) async throws -> DownloadVideoAnswer {
        guard client.baseURL.scheme?.lowercased() == "https" else { throw PlexDownloadRefusal.notSecure }
        let recordID = DownloadRecordKey.make(itemId: itemID, serverID: client.serverID)
        let title = try await client.downloadable(itemID, libraries: { try await libraries.answer() }, plexPass: { try await plexPass.answer() })
        let made = DownloadQuality.effectiveQuality(
            requested: quality, sourceIsCompatible: DeviceMediaCompatibility.canRemuxForDownload(title.source))
        var request: URLRequest?
        // The file as it is, if it opens here and leaves no subtitle behind.
        if made == .original, title.chosenSubtitle == nil, DeviceMediaCompatibility.canDirectPlayOnDevice(title.source) {
            request = await client.fileRequest(title.filePath)
        } else {
            request = await client.videoRequest(try await entry(itemID, quality: made, title: title, recordID: recordID))
        }
        guard let request else { throw PlexError.decoding }
        // The server's address may have changed since.
        guard request.url?.scheme?.lowercased() == "https" else { throw PlexDownloadRefusal.notSecure }
        // Only a file the server hands out itself.
        guard try await client.answersItself(request) else { throw PlexDownloadRefusal.sentElsewhere }
        let askedAt = min(await libraries.askedAt, await plexPass.askedAt)
        return DownloadVideoAnswer(request: request, source: title.source, quality: made, askedAt: askedAt)
    }

    /// The one the server is preparing or has ready, else a new one.
    private func entry(
        _ itemID: String, quality: DownloadQuality, title: PlexDownloadable, recordID: String
    ) async throws -> PlexDownloadEntry {
        var added = DownloadClock.now
        if let kept = PlexDownloadEntries.kept(recordID), kept.quality == quality,
           PlexDownloadEntries.subtitle(recordID)?.index == title.chosenSubtitle?.index {
            if try await client.state(of: kept.entry) != .gone { return kept.entry }
            // The same wait goes on: it is not to last for ever.
            added = kept.added
            // Lost, it takes up no room: not even while a new one has to wait.
            await PlexDownloadEntries.finish(recordID)
        }
        var limits: PlexDownloadLimits?
        if let bitrate = quality.maxBitrate, let width = quality.maxWidth {
            limits = PlexDownloadLimits(bitsPerSecond: bitrate, width: width)
        }
        // The server may have lost the one that was let through as it had it.
        guard await !DownloadManager.shared.isPreparingEnough(on: client.serverID, besides: recordID) else {
            throw PlexDownloadEntries.NoRoom()
        }
        let entry = try await client.addDownload(itemID, limits: limits, withSubtitle: title.chosenSubtitle != nil)
        let subtitle = title.chosenSubtitle.flatMap { stream in
            stream.index.map {
                let language = stream.language ?? stream.displayTitle ?? "und"
                return PlexDownloadEntries.Subtitle(index: $0, language: language, title: stream.displayTitle ?? language)
            }
        }
        await PlexDownloadEntries.keep(.init(entry: entry, quality: quality, added: added), subtitle: subtitle, recordID: recordID)
        return entry
    }

    func artworkRequest(_ artwork: DownloadPicture, itemID: String) -> URLRequest? {
        let url = switch artwork {
        case .poster: client.syncImageURL(itemId: itemID, imageType: "Primary", maxWidth: 400, tag: nil, serverURL: nil)
        case .backdrop: client.syncImageURL(itemId: itemID, imageType: "Backdrop", maxWidth: 1280, tag: nil, serverURL: nil)
        }
        return url.map {
            var request = URLRequest(url: $0)
            for (field, value) in PlexHTTP.headers(token: client.token, defaults: .standard) where field != "Accept" {
                request.setValue(value, forHTTPHeaderField: field)
            }
            return request
        }
    }

    func subtitleRequest(itemID: String, streamIndex: Int) async throws -> URLRequest? {
        if let request = await client.subtitleRequest(itemId: itemID, mediaSourceId: nil, subtitleIndex: streamIndex) { return request }
        // Not there, or not found out: this throws then.
        _ = try await client.downloadSources(itemID)
        return await client.subtitleRequest(itemId: itemID, mediaSourceId: nil, subtitleIndex: streamIndex)
    }

    /// Only the subtitles that are files of their own: the server gives out no
    /// others.
    func playbackInfo(itemID: String, itemType: ItemType?) async throws -> PlaybackInfoResponse {
        PlaybackInfoResponse(mediaSources: try await client.downloadSources(itemID), playSessionId: nil)
    }

    func subtitlesToChoose(itemID: String) async -> [DownloadSubtitleChoice] {
        (try? await client.subtitlesToChoose(itemID)) ?? []
    }

    /// Kept on the server, as a choice in the player is.
    func choose(_ subtitle: DownloadSubtitleChoice, itemID: String) async {
        await client.storeTrackPicks(
            StreamTrackRequest(mediaSourceId: subtitle.sourceID, subtitleStreamIndex: subtitle.index), itemId: itemID)
    }

    func item(_ itemID: String) async throws -> BaseItemDto {
        try await client.getItem(itemId: itemID)
    }

    func timeline(itemID: String) async throws -> DownloadTimelineOffer {
        guard client.baseURL.scheme?.lowercased() == "https" else { throw PlexDownloadRefusal.notSecure }
        let timeline = try await client.downloadTimeline(itemID)
        guard let index = timeline.index, index.url?.scheme?.lowercased() == "https" else {
            return DownloadTimelineOffer(chapters: timeline.chapters)
        }
        return DownloadTimelineOffer(chapters: timeline.chapters, layout: timeline.layout, pictures: .index(index))
    }

    func token(sentIn request: URLRequest?) -> DownloadSentToken {
        guard let sent = request?.value(forHTTPHeaderField: "X-Plex-Token") else { return .unknown }
        return sent == client.token ? .current : .replaced
    }

    func checkToken() async -> DownloadTokenCheck {
        do {
            _ = try await client.fetch("/library/sections")
            return .accepted
        } catch PlexError.unauthorized {
            return .refused
        } catch {
            return .unknown
        }
    }
}

/// An answer that holds for a whole round of questions: a season's episodes
/// share their library and the viewer's Plex Pass. Asked again once it is too
/// old to count: iOS may have stopped the app in the middle of the round. No
/// answer isn't kept.
actor AskedOnce<Answer: Sendable> {
    private let ask: @Sendable () async throws -> Answer
    private var kept: Answer?
    /// When the one kept was asked for, not when it came.
    private(set) var askedAt = Date.distantPast

    init(_ ask: @escaping @Sendable () async throws -> Answer) {
        self.ask = ask
    }

    func answer() async throws -> Answer {
        let now = DownloadClock.now
        if let kept, now.timeIntervalSince(askedAt) < DownloadVideoAnswer.lifetime { return kept }
        let answer = try await ask()
        kept = answer
        askedAt = now
        return answer
    }
}
