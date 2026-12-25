import Foundation

/// Pure functions that turn Plex DTOs (`PlexModels.swift`) into the models the
/// screens already use (`BaseItemDto`, `JellyfinLibrary`, `MediaSourceInfo`,
/// `MediaStream`, `MediaSegmentDto`). No I/O and no state: everything here is
/// safe to call from any isolation domain.
///
/// Ids: an item's id is its Plex `ratingKey`. A library section's id carries
/// `sectionIdPrefix`, because section keys are small integers that can equal a
/// `ratingKey` on the same server; a section id must never be read as an item id.
enum PlexTranslator {
    static let sectionIdPrefix = "plex-section-"

    /// Plex milliseconds to Jellyfin ticks (100 ns).
    static let ticksPerMillisecond: Int64 = 10_000

    // MARK: - Items

    /// `libraryName` wins over the item's own `librarySectionTitle` (list
    /// responses carry the section title on the container, not the items).
    static func item(_ m: PlexMetadata, libraryName: String?) -> BaseItemDto {
        let type = itemType(m.type)
        let isEpisode = type == .episode
        let isSeason = type == .season
        let images = imageFields(m)
        let firstPartStreams = m.media?.first?.parts?.first?.streams?.map(stream)

        var item = BaseItemDto(
            id: m.ratingKey ?? "",
            name: m.title ?? "",
            type: type,
            seriesName: isEpisode ? m.grandparentTitle : (isSeason ? m.parentTitle : nil),
            seriesId: isEpisode ? m.grandparentRatingKey : (isSeason ? m.parentRatingKey : nil),
            seasonId: isEpisode ? m.parentRatingKey : nil,
            parentId: m.parentRatingKey ?? m.librarySectionID.map { sectionIdPrefix + String($0) },
            indexNumber: (isEpisode || isSeason) ? m.index : nil,
            // A season's parentIndex is its show's index, which means nothing here.
            parentIndexNumber: isEpisode ? m.parentIndex : nil,
            overview: m.summary,
            runTimeTicks: m.duration.map { Int64($0) * ticksPerMillisecond },
            userData: userData(m),
            imageTags: images.own.isEmpty ? nil : images.own,
            backdropImageTags: images.backdrop.map { [$0] },
            parentBackdropImageTags: images.parentBackdrop.map { [$0.tag] },
            primaryImageAspectRatio: nil,
            mediaType: isPlayable(type) ? "Video" : nil,
            libraryName: libraryName ?? m.librarySectionTitle,
            productionYear: m.year,
            communityRating: m.audienceRating ?? m.rating,
            officialRating: m.contentRating,
            genres: m.genres?.compactMap(\.tag),
            taglines: m.tagline.map { [$0] },
            people: people(m),
            criticRating: nil,
            premiereDate: m.originallyAvailableAt,
            chapters: chapters(m),
            path: nil,
            remoteTrailers: nil,
            localTrailerCount: m.trailerCount,
            mediaStreams: firstPartStreams
        )
        item.parentBackdropItemId = images.parentBackdrop?.itemId
        item.parentLogoItemId = images.parentLogo?.itemId
        item.parentLogoImageTag = images.parentLogo?.tag
        if isEpisode {
            item.seriesPrimaryImageTag = imageTag(fromPath: m.grandparentThumb)
        } else if isSeason {
            item.seriesPrimaryImageTag = imageTag(fromPath: m.parentThumb)
        }
        let ids = providerIds(m.guids ?? [])
        item.providerIds = ids.isEmpty ? nil : ids
        item.sortName = m.titleSort ?? m.title
        item.trickplay = scrubbingPictures(m)
        return item
    }

    private static func itemType(_ plexType: String?) -> ItemType {
        switch plexType {
        case "movie": return .movie
        case "show": return .series
        case "season": return .season
        case "episode": return .episode
        case "clip": return .video
        case "collection": return .boxSet
        default: return .unknown
        }
    }

    private static func isPlayable(_ type: ItemType) -> Bool {
        type == .movie || type == .episode || type == .video
    }

    // MARK: - Libraries

    /// Movie and show sections become libraries. Photo and other-video
    /// sections return nil: they are hidden in v1. Music is hidden by
    /// `JellyfinLibrary.isListed`, as on Jellyfin.
    static func library(_ d: PlexDirectory) -> JellyfinLibrary? {
        guard let key = d.key, !key.isEmpty else { return nil }
        let collectionType: String
        switch d.type {
        case "movie": collectionType = "movies"
        case "show": collectionType = "tvshows"
        case "artist": collectionType = "music"
        default: return nil
        }
        let library = JellyfinLibrary(id: sectionIdPrefix + key, name: d.title ?? "", collectionType: collectionType, imageTags: nil)
        return library.isListed ? library : nil
    }

    // MARK: - User data

    static func userData(_ m: PlexMetadata) -> UserItemDataDto {
        let unplayed: Int? = {
            guard let leaves = m.leafCount, let viewed = m.viewedLeafCount else { return nil }
            return max(0, leaves - viewed)
        }()
        let played: Bool
        if m.type == "show" || m.type == "season" {
            if let leaves = m.leafCount, let viewed = m.viewedLeafCount {
                played = leaves > 0 && viewed >= leaves
            } else {
                played = false
            }
        } else {
            played = (m.viewCount ?? 0) > 0
        }
        return UserItemDataDto(
            playbackPositionTicks: Int64(m.viewOffset ?? 0) * ticksPerMillisecond,
            playCount: m.viewCount ?? 0,
            isFavorite: nil,
            played: played,
            lastPlayedDate: m.lastViewedAt.map {
                Date(timeIntervalSince1970: TimeInterval($0)).formatted(.iso8601)
            },
            unplayedItemCount: unplayed
        )
    }

    // MARK: - People

    /// Cast, then directors, then writers. `primaryImageTag` carries the
    /// absolute plex.tv thumb URL; the artwork builder hands it out as is.
    static func people(_ m: PlexMetadata) -> [PersonInfo] {
        func map(_ tags: [PlexTag]?, type: String) -> [PersonInfo] {
            (tags ?? []).compactMap { tag in
                guard let name = tag.tag, !name.isEmpty else { return nil }
                return PersonInfo(
                    id: tag.id.map(String.init) ?? name,
                    name: name,
                    role: tag.role,
                    type: type,
                    primaryImageTag: tag.thumb
                )
            }
        }
        return map(m.roles, type: "Actor") + map(m.directors, type: "Director") + map(m.writers, type: "Writer")
    }

    // MARK: - Provider ids

    /// `tmdb://123` → `"Tmdb": "123"`, likewise `tvdb://` and `imdb://`.
    /// Plex's own `plex://` guids and anything else are dropped.
    static func providerIds(_ guids: [PlexGuid]) -> [String: String] {
        let names = ["tmdb": "Tmdb", "tvdb": "Tvdb", "imdb": "Imdb"]
        var ids: [String: String] = [:]
        for guid in guids {
            guard let raw = guid.id, let range = raw.range(of: "://") else { continue }
            let scheme = raw[..<range.lowerBound].lowercased()
            let value = String(raw[range.upperBound...])
            guard let name = names[scheme], !value.isEmpty, ids[name] == nil else { continue }
            ids[name] = value
        }
        return ids
    }

    // MARK: - Media sources and streams

    /// One source per `Part` of every `Media`. Server file paths are never
    /// exposed, and whether a part plays directly is left to the decision call.
    static func mediaSources(_ m: PlexMetadata) -> [MediaSourceInfo] {
        (m.media ?? []).flatMap { media in
            (media.parts ?? []).compactMap { part -> MediaSourceInfo? in
                guard let partId = part.id else { return nil }
                let streams = part.streams ?? []
                let audio = streams.filter { $0.streamType == 2 }
                let defaultAudio = audio.first { $0.selected == true } ?? audio.first { $0.isDefault == true }
                return MediaSourceInfo(
                    id: String(partId),
                    path: nil,
                    container: part.container ?? media.container,
                    supportsDirectPlay: nil,
                    supportsDirectStream: nil,
                    supportsTranscoding: true,
                    transcodingUrl: nil,
                    mediaStreams: streams.map(stream),
                    bitrate: media.bitrate.map { $0 * 1000 },
                    defaultAudioStreamIndex: defaultAudio?.id
                )
            }
        }
    }

    /// Plex writes "name (details)". A track whose name is blank comes as
    /// " (English EAC3 5.1)": show the details alone.
    static func trackTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("("), trimmed.hasSuffix(")"),
              !trimmed.dropFirst().contains("(") else { return trimmed }
        return String(trimmed.dropFirst().dropLast())
    }

    /// `index` is the Plex stream id: what `PUT /library/parts/{id}` takes to
    /// pick a track. External subtitles carry their fetch path in `deliveryUrl`.
    static func stream(_ s: PlexStream) -> MediaStream {
        let type: String?
        switch s.streamType {
        case 1: type = "Video"
        case 2: type = "Audio"
        case 3: type = "Subtitle"
        default: type = nil
        }
        let isExternal = s.key != nil
        return MediaStream(
            type: type,
            codec: s.codec,
            language: s.languageCode,
            displayTitle: (s.extendedDisplayTitle ?? s.displayTitle).map(trackTitle),
            title: s.title,
            height: s.height,
            width: s.width,
            channels: s.channels,
            index: s.id,
            isDefault: s.isDefault,
            isExternal: isExternal,
            isForced: s.forced,
            videoRangeType: s.streamType == 1 ? videoRangeType(s) : nil,
            bitRate: s.bitrate.map { $0 * 1000 },
            deliveryUrl: s.key,
            deliveryMethod: isExternal ? "External" : "Embed",
            profile: s.profile,
            realFrameRate: s.streamType == 1 ? s.frameRate.map(Float.init) : nil
        )
    }

    /// Jellyfin's `VideoRangeType` vocabulary, which
    /// `DeviceMediaCompatibility` already understands.
    static func videoRangeType(_ s: PlexStream) -> String {
        if s.doviPresent == true {
            switch s.doviProfile {
            case 5:
                return "DOVI"
            case 7, 8:
                switch s.doviBLCompatID {
                case 1: return "DOVIWithHDR10"
                case 4: return "DOVIWithHLG"
                case 2: return "DOVIWithSDR"
                default: break
                }
            default:
                break
            }
        }
        switch s.colorTrc {
        case "smpte2084": return "HDR10"
        case "arib-std-b67": return "HLG"
        default: return "SDR"
        }
    }

    // MARK: - Markers

    /// `intro` → `.intro`, `credits` → `.outro`, anything else `.unknown`
    /// (which the player never skips). In time order; markers without both
    /// offsets are dropped.
    static func segments(_ markers: [PlexMarker]) -> [MediaSegmentDto] {
        markers.compactMap { marker -> MediaSegmentDto? in
            guard let start = marker.startTimeOffset, let end = marker.endTimeOffset else { return nil }
            let type = marker.type ?? "unknown"
            let segmentType: MediaSegmentType
            switch type {
            case "intro": segmentType = .intro
            case "credits": segmentType = .outro
            default: segmentType = .unknown
            }
            return MediaSegmentDto(
                id: "\(type)-\(start)",
                type: segmentType,
                startSeconds: Double(start) / 1000,
                endSeconds: Double(end) / 1000
            )
        }
        .sorted { $0.startSeconds < $1.startSeconds }
    }

    // MARK: - Images

    /// The last path component of a Plex image path, which changes whenever
    /// the image does: `/library/metadata/1/thumb/1699` → `1699`.
    static func imageTag(fromPath path: String?) -> String? {
        guard let path, let last = path.split(separator: "/").last, !last.isEmpty else { return nil }
        return String(last)
    }

    /// The item a `/library/metadata/{ratingKey}/…` image path belongs to.
    private static func imageOwner(fromPath path: String?) -> String? {
        guard let path else { return nil }
        let parts = path.split(separator: "/")
        guard parts.count >= 3, parts[0] == "library", parts[1] == "metadata" else { return nil }
        return String(parts[2])
    }

    private struct ParentImage {
        let itemId: String
        let tag: String
    }

    private struct ImageFields {
        var own: [String: String] = [:]
        var backdrop: String?
        var parentBackdrop: ParentImage?
        var parentLogo: ParentImage?
    }

    /// Splits artwork into the item's own images and inherited ones, which is
    /// how `BaseItemDto.imageTag(for:itemId:)` reads them. An episode or
    /// season inherits its show's `art` and `clearLogo`: those paths name the
    /// show, so they land in the `Parent…` fields with the show's id.
    private static func imageFields(_ m: PlexMetadata) -> ImageFields {
        var fields = ImageFields()
        let ownId = m.ratingKey
        fields.own["Primary"] = imageTag(fromPath: m.thumb)

        func place(_ path: String?) -> (own: String?, parent: ParentImage?) {
            guard let tag = imageTag(fromPath: path) else { return (nil, nil) }
            if let owner = imageOwner(fromPath: path), owner != ownId {
                return (nil, ParentImage(itemId: owner, tag: tag))
            }
            return (tag, nil)
        }

        let art = place(m.art)
        fields.backdrop = art.own
        fields.parentBackdrop = art.parent
        if m.type == "episode", fields.parentBackdrop == nil,
           let showId = m.grandparentRatingKey, let tag = imageTag(fromPath: m.grandparentArt) {
            fields.parentBackdrop = ParentImage(itemId: showId, tag: tag)
        }

        let logo = place(m.images?.first { $0.type == "clearLogo" }?.url)
        fields.own["Logo"] = logo.own
        fields.parentLogo = logo.parent
        return fields
    }
}
