import XCTest
@testable import Sashimi

/// `PlexTranslator` turns recorded Plex responses into the models the
/// screens already use. Values come from the scrubbed fixtures in
/// `SashimiTests/Fixtures/Plex`; edge cases the fixtures don't carry are
/// decoded from small inline JSON snippets.
final class PlexTranslatorTests: XCTestCase {
    private let decoder = JSONDecoder()

    private func container(_ fixture: String) throws -> PlexMediaContainer {
        try decoder.decode(PlexResponse<PlexMediaContainer>.self, from: PlexFixture.load(fixture)).mediaContainer
    }

    private func metadata(_ fixture: String) throws -> PlexMetadata {
        try XCTUnwrap(container(fixture).metadata?.first)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try decoder.decode(T.self, from: Data(json.utf8))
    }

    // MARK: - Items

    func testMovieTranslatesCoreFields() throws {
        let movie = try metadata("metadata-movie")
        let item = PlexTranslator.item(movie, libraryName: "Movies")

        XCTAssertEqual(item.id, "47673")
        XCTAssertEqual(item.id, movie.ratingKey)
        XCTAssertEqual(item.type, .movie)
        XCTAssertEqual(item.name, "Title 6")
        XCTAssertEqual(item.runTimeTicks, 8_580_000 * 10_000)
        XCTAssertEqual(item.productionYear, 2012)
        XCTAssertEqual(item.officialRating, "PG-13")
        XCTAssertEqual(item.communityRating, 7.0)
        XCTAssertEqual(item.overview, "A summary.")
        XCTAssertEqual(item.taglines, ["A tagline."])
        XCTAssertEqual(item.genres, ["Action", "Adventure", "Science Fiction", "Thriller"])
        XCTAssertEqual(item.premiereDate, "2012-01-01")
        XCTAssertEqual(item.libraryName, "Movies")
        XCTAssertEqual(item.mediaType, "Video")
        XCTAssertNil(item.path, "server file paths never leave the translator")
        // A movie sits directly in its library section: the parent is the
        // prefixed section id, never a bare section key that could equal a ratingKey.
        XCTAssertEqual(item.parentId, PlexTranslator.sectionIdPrefix + "1")
        XCTAssertEqual(item.imageTags?["Primary"], "1700000000")
        XCTAssertEqual(item.imageTags?["Logo"], "1700000000")
        XCTAssertEqual(item.backdropImageTags, ["1700000000"])
        XCTAssertEqual(item.qualityBadge, "4K", "item streams feed the cover-art resolution chip")
        XCTAssertEqual(item.userData?.played, true)
        XCTAssertEqual(item.userData?.playCount, 1)
        XCTAssertNil(item.userData?.isFavorite, "Plex has no favorites")
    }

    func testEpisodeTranslatesSeriesLinks() throws {
        let episode = try metadata("metadata-episode-dv")
        let item = PlexTranslator.item(episode, libraryName: nil)

        XCTAssertEqual(item.type, .episode)
        XCTAssertEqual(item.id, "47783")
        XCTAssertEqual(item.seriesId, "47781")
        XCTAssertEqual(item.seriesId, episode.grandparentRatingKey)
        XCTAssertEqual(item.seasonId, "47782")
        XCTAssertEqual(item.seasonId, episode.parentRatingKey)
        XCTAssertEqual(item.parentId, "47782")
        XCTAssertEqual(item.indexNumber, 1)
        XCTAssertEqual(item.parentIndexNumber, 1)
        XCTAssertEqual(item.seriesName, "Title 13")
        XCTAssertEqual(item.libraryName, "TV Shows", "falls back to the item's own section title")
        XCTAssertEqual(item.seriesPrimaryImageTag, "1700000000")
        XCTAssertEqual(item.parentBackdropItemId, "47781")
        XCTAssertEqual(item.parentBackdropImageTags, ["1700000000"])
        XCTAssertEqual(item.imageTag(for: "Backdrop", itemId: "47781"), "1700000000")
        XCTAssertEqual(item.imageTag(for: "Primary", itemId: "47781"), "1700000000")
        XCTAssertEqual(item.imageTags?["Primary"], "1700000000")
        XCTAssertNil(item.backdropImageTags, "an episode's backdrop belongs to its show")
    }

    func testEpisodeWithoutArtFallsBackToGrandparentArt() throws {
        let episode = try decode(PlexMetadata.self, """
        {"ratingKey":"500","type":"episode","title":"E","grandparentRatingKey":"300",
         "thumb":"/library/metadata/500/thumb/11",
         "grandparentArt":"/library/metadata/300/art/22",
         "grandparentThumb":"/library/metadata/300/thumb/33"}
        """)
        let item = PlexTranslator.item(episode, libraryName: nil)
        XCTAssertEqual(item.imageTags?["Primary"], "11")
        XCTAssertNil(item.backdropImageTags)
        XCTAssertEqual(item.parentBackdropItemId, "300")
        XCTAssertEqual(item.parentBackdropImageTags, ["22"])
        XCTAssertEqual(item.seriesPrimaryImageTag, "33")
    }

    func testSeasonLinksToShowAndCarriesShowLogo() throws {
        let season = try metadata("children-seasons")
        let item = PlexTranslator.item(season, libraryName: nil)

        XCTAssertEqual(item.type, .season)
        XCTAssertEqual(item.id, "47782")
        XCTAssertEqual(item.seriesId, "47781")
        XCTAssertEqual(item.parentId, "47781")
        XCTAssertNil(item.seasonId)
        XCTAssertEqual(item.indexNumber, 1)
        XCTAssertEqual(item.seriesName, "Title 13")
        // The season's clearLogo belongs to the show, so it is a parent logo.
        XCTAssertNil(item.imageTags?["Logo"])
        XCTAssertEqual(item.parentLogoItemId, "47781")
        XCTAssertEqual(item.parentLogoImageTag, "1700000000")
        XCTAssertEqual(item.userData?.unplayedItemCount, 4)
    }

    func testShowUnplayedCountFromLeafCounts() throws {
        let show = try metadata("metadata-show")
        let item = PlexTranslator.item(show, libraryName: nil)
        XCTAssertEqual(item.type, .series)
        XCTAssertEqual(item.parentId, PlexTranslator.sectionIdPrefix + "2")
        // Fixture: leafCount 6, viewedLeafCount 2.
        XCTAssertEqual(item.userData?.unplayedItemCount, 4)
        XCTAssertEqual(item.userData?.played, false)

        let partly = try decode(PlexMetadata.self, #"{"ratingKey":"9","type":"show","leafCount":10,"viewedLeafCount":4}"#)
        XCTAssertEqual(PlexTranslator.userData(partly).unplayedItemCount, 6)
        XCTAssertEqual(PlexTranslator.userData(partly).played, false)

        let watched = try decode(PlexMetadata.self, #"{"ratingKey":"9","type":"show","leafCount":10,"viewedLeafCount":10}"#)
        XCTAssertEqual(PlexTranslator.userData(watched).unplayedItemCount, 0)
        XCTAssertEqual(PlexTranslator.userData(watched).played, true)

        let unknown = try decode(PlexMetadata.self, #"{"ratingKey":"9","type":"show","leafCount":10}"#)
        XCTAssertNil(PlexTranslator.userData(unknown).unplayedItemCount)
    }

    func testResumePositionFromViewOffset() throws {
        let resume = try XCTUnwrap(container("hub-continue-watching").metadata?.first { $0.viewOffset != nil })
        XCTAssertEqual(resume.viewOffset, 600_000)
        let userData = PlexTranslator.userData(resume)
        XCTAssertEqual(userData.playbackPositionTicks, 6_000_000_000)

        let lastViewed = try decode(PlexMetadata.self, #"{"ratingKey":"9","type":"movie","viewCount":2,"lastViewedAt":1700000000}"#)
        let data = PlexTranslator.userData(lastViewed)
        XCTAssertEqual(data.playCount, 2)
        XCTAssertEqual(data.played, true)
        XCTAssertEqual(data.lastPlayedDate, "2023-11-14T22:13:20Z")
    }

    func testTrailerClipsBecomeVideos() throws {
        let clip = try metadata("extras")
        XCTAssertEqual(clip.type, "clip")
        XCTAssertEqual(PlexTranslator.item(clip, libraryName: nil).type, .video)
    }

    func testPeopleCarryRoleTypeAndAbsoluteThumb() throws {
        let people = PlexTranslator.people(try metadata("metadata-movie"))
        let actor = try XCTUnwrap(people.first)
        XCTAssertEqual(actor.id, "195631")
        XCTAssertEqual(actor.name, "Person 22")
        XCTAssertEqual(actor.role, "Character 1")
        XCTAssertEqual(actor.type, "Actor")
        XCTAssertEqual(actor.primaryImageTag,
                       "https://metadata-static.plex.tv/fixture/bf19014e0d1cbd91a19feeca11184551.jpg")
        XCTAssertTrue(people.contains { $0.type == "Director" && $0.name == "Person 19" })
        XCTAssertTrue(people.contains { $0.type == "Writer" && $0.name == "Person 20" })
    }

    // MARK: - Provider ids

    func testGuidsBecomeProviderIds() throws {
        let movie = try metadata("metadata-movie")
        let ids = PlexTranslator.providerIds(try XCTUnwrap(movie.guids))
        XCTAssertEqual(ids, ["Imdb": "tt9000001", "Tmdb": "9000002", "Tvdb": "9000003"])
        XCTAssertEqual(PlexTranslator.item(movie, libraryName: nil).providerIds, ids)

        let odd = try decode([PlexGuid].self, #"[{"id":"plex://movie/abc"},{"id":"tmdb://"},{"id":"local://1"}]"#)
        XCTAssertEqual(PlexTranslator.providerIds(odd), [:])
    }

    // MARK: - Libraries

    func testMovieAndShowSectionsBecomePrefixedLibraries() throws {
        let libraries = try XCTUnwrap(container("sections").directories).compactMap(PlexTranslator.library)
        XCTAssertEqual(libraries.map(\.id), ["plex-section-1", "plex-section-2", "plex-section-5"])
        XCTAssertEqual(libraries.map(\.collectionType), ["movies", "tvshows", "tvshows"])
        XCTAssertEqual(libraries.first?.name, "Movies")
    }

    func testMusicAndPhotoSectionsAreHidden() throws {
        for type in ["artist", "photo", "clip"] {
            let directory = try decode(PlexDirectory.self, #"{"key":"7","title":"Hidden","type":"\#(type)"}"#)
            XCTAssertNil(PlexTranslator.library(directory), type)
        }
    }

    // MARK: - Media sources and streams

    func testStreamsMapTypesIndexesAndExternal() throws {
        let sources = PlexTranslator.mediaSources(try metadata("metadata-movie"))
        XCTAssertEqual(sources.count, 1)
        let source = try XCTUnwrap(sources.first)
        XCTAssertEqual(source.id, "83566")
        XCTAssertEqual(source.container, "mkv")
        XCTAssertEqual(source.bitrate, 33_000_000)
        XCTAssertNil(source.supportsDirectPlay, "the decision call fills this in")
        XCTAssertEqual(source.supportsTranscoding, true)
        XCTAssertNil(source.transcodingUrl)
        XCTAssertEqual(source.defaultAudioStreamIndex, 442_529, "the selected audio stream")

        XCTAssertGreaterThanOrEqual(source.audioStreams.count, 2)
        XCTAssertEqual(source.mediaStreams?.first?.type, "Video")
        XCTAssertEqual(source.audioStreams.first?.index, 442_529, "index is the Plex stream id")
        XCTAssertEqual(source.audioStreams.first?.displayTitle, "English (TRUEHD 7.1 + Atmos)")
        XCTAssertEqual(source.audioStreams.first?.language, "eng")
        XCTAssertEqual(source.audioStreams.first?.isDefault, true)

        let external = try XCTUnwrap(source.subtitleStreams.first { $0.index == 1_442_535 })
        XCTAssertEqual(external.isExternal, true)
        XCTAssertEqual(external.deliveryMethod, "External")
        XCTAssertEqual(external.deliveryUrl, "/library/streams/1442535")

        let embedded = try XCTUnwrap(source.subtitleStreams.first { $0.index == 442_532 })
        XCTAssertEqual(embedded.isExternal, false)
        XCTAssertEqual(embedded.deliveryMethod, "Embed")
        XCTAssertNil(embedded.deliveryUrl)
        XCTAssertTrue(source.subtitleStreams.contains { $0.codec == "pgs" })
    }

    func testDefaultAudioFallsBackToDefaultStream() throws {
        let json = #"""
        {"ratingKey":"9","type":"movie","Media":[{"bitrate":1000,"Part":[{"id":5,"Stream":[
          {"id":11,"streamType":2,"codec":"aac"},
          {"id":12,"streamType":2,"codec":"ac3","default":true},
          {"id":13,"streamType":4}
        ]}]}]}
        """#
        let source = try XCTUnwrap(PlexTranslator.mediaSources(try decode(PlexMetadata.self, json)).first)
        XCTAssertEqual(source.defaultAudioStreamIndex, 12)
        XCTAssertNil(source.mediaStreams?.last?.type, "unknown stream types stay untyped")
    }

    func testHDR10AndDolbyVisionRanges() throws {
        let movieVideo = try XCTUnwrap(try metadata("metadata-movie").media?.first?.parts?.first?.streams?
            .first { $0.streamType == 1 })
        XCTAssertEqual(PlexTranslator.videoRangeType(movieVideo), "HDR10")
        XCTAssertEqual(PlexTranslator.stream(movieVideo).videoRangeType, "HDR10")

        let dvVideo = try XCTUnwrap(try metadata("metadata-episode-dv").media?.first?.parts?.first?.streams?
            .first { $0.streamType == 1 })
        XCTAssertEqual(PlexTranslator.videoRangeType(dvVideo), "DOVIWithHDR10")

        let cases: [(String, String)] = [
            (#"{"streamType":1,"DOVIPresent":true,"DOVIProfile":5,"colorTrc":"smpte2084"}"#, "DOVI"),
            (#"{"streamType":1,"DOVIPresent":true,"DOVIProfile":8,"DOVIBLCompatID":4}"#, "DOVIWithHLG"),
            (#"{"streamType":1,"DOVIPresent":true,"DOVIProfile":8,"DOVIBLCompatID":2}"#, "DOVIWithSDR"),
            (#"{"streamType":1,"DOVIPresent":true,"DOVIProfile":7,"DOVIBLCompatID":1}"#, "DOVIWithHDR10"),
            (#"{"streamType":1,"DOVIPresent":true,"DOVIProfile":7,"DOVIBLCompatID":6,"colorTrc":"smpte2084"}"#, "HDR10"),
            (#"{"streamType":1,"colorTrc":"arib-std-b67"}"#, "HLG"),
            (#"{"streamType":1,"colorTrc":"bt709"}"#, "SDR"),
            (#"{"streamType":1}"#, "SDR")
        ]
        for (json, expected) in cases {
            XCTAssertEqual(PlexTranslator.videoRangeType(try decode(PlexStream.self, json)), expected, json)
        }
        let audio = try decode(PlexStream.self, #"{"id":1,"streamType":2}"#)
        XCTAssertNil(PlexTranslator.stream(audio).videoRangeType, "only video streams carry a range")
    }

    /// The TV is asked for the title's frame rate on mpv (`DisplayCriteriaPlan`).
    func testVideoFrameRateCarriesOver() throws {
        let video = try decode(PlexStream.self, #"{"id":1,"streamType":1,"frameRate":"23.976"}"#)
        XCTAssertEqual(PlexTranslator.stream(video).realFrameRate ?? 0, 23.976, accuracy: 0.0001)
        let numeric = try decode(PlexStream.self, #"{"id":1,"streamType":1,"frameRate":50}"#)
        XCTAssertEqual(PlexTranslator.stream(numeric).realFrameRate, 50)
        let audio = try decode(PlexStream.self, #"{"id":2,"streamType":2,"frameRate":24}"#)
        XCTAssertNil(PlexTranslator.stream(audio).realFrameRate, "only video streams carry a rate")
    }

    func testMediaSourceNeverExposesFilePath() throws {
        for fixture in ["metadata-movie", "metadata-episode-dv"] {
            let sources = PlexTranslator.mediaSources(try metadata(fixture))
            XCTAssertFalse(sources.isEmpty, fixture)
            XCTAssertTrue(sources.allSatisfy { $0.path == nil }, fixture)
        }
    }

    // MARK: - Markers

    func testMarkersBecomeSkipSegments() throws {
        let movieSegments = PlexTranslator.segments(try XCTUnwrap(try metadata("metadata-movie").markers))
        XCTAssertEqual(movieSegments.map(\.type), [.intro, .outro])
        XCTAssertEqual(movieSegments.map(\.startSeconds), [60, 7980])
        XCTAssertEqual(movieSegments.map(\.endSeconds), [180, 8580])
        XCTAssertEqual(movieSegments.map(\.id), ["intro-60000", "credits-7980000"])

        // The episode lists credits before intro: segments come back in time order.
        let episodeSegments = PlexTranslator.segments(try XCTUnwrap(try metadata("metadata-episode-dv").markers))
        XCTAssertEqual(episodeSegments.map(\.type), [.intro, .outro])
        XCTAssertEqual(episodeSegments.map(\.startSeconds), [360, 2220])

        let other = try decode([PlexMarker].self, #"[{"type":"commercial","startTimeOffset":1500,"endTimeOffset":2500},{"type":"intro"}]"#)
        let segments = PlexTranslator.segments(other)
        XCTAssertEqual(segments.map(\.type), [.unknown], "markers without offsets are dropped")
        XCTAssertEqual(segments.first?.startSeconds, 1.5)
    }

    func testABlankTrackNameLeavesItsDetails() throws {
        let streams = try decode([PlexStream].self, #"""
        [{"id":1,"streamType":2,"extendedDisplayTitle":" (English EAC3 5.1 + Atmos)"},
         {"id":2,"streamType":2,"extendedDisplayTitle":"English (TRUEHD 7.1 + Atmos)"},
         {"id":3,"streamType":3,"displayTitle":"(Forced) English (SRT)"}]
        """#).map(PlexTranslator.stream)
        XCTAssertEqual(streams.map(\.displayTitle),
                       ["English EAC3 5.1 + Atmos", "English (TRUEHD 7.1 + Atmos)", "(Forced) English (SRT)"])
    }

    // MARK: - Image tags

    func testImageTagFromPath() {
        XCTAssertEqual(PlexTranslator.imageTag(fromPath: "/library/metadata/1/thumb/1699"), "1699")
        XCTAssertEqual(PlexTranslator.imageTag(fromPath: "/library/metadata/47673/clearLogo/1700000000"), "1700000000")
        XCTAssertNil(PlexTranslator.imageTag(fromPath: nil))
        XCTAssertNil(PlexTranslator.imageTag(fromPath: ""))
        XCTAssertNil(PlexTranslator.imageTag(fromPath: "/"))
    }

    // MARK: - Trailers

    /// The detail screens show Trailer when `localTrailerCount > 0`. Plex
    /// carries trailers as `Extras` on the single-item answer; the count was
    /// never filled in, so no Plex title ever showed the Trailer button.
    func testExtrasTrailersBecomeTheLocalTrailerCount() throws {
        let m = try decode(PlexMetadata.self, """
        {"ratingKey":"1","type":"movie","title":"A","Extras":{"size":3,"Metadata":[
          {"ratingKey":"9","type":"clip","subtype":"trailer","title":"Trailer 1"},
          {"ratingKey":"10","type":"clip","subtype":"featurette","title":"Making of"},
          {"ratingKey":"11","type":"clip","subtype":"trailer","title":"Trailer 2"}]}}
        """)
        XCTAssertEqual(PlexTranslator.item(m, libraryName: nil).localTrailerCount, 2)
    }

    func testExtrasWithoutTrailersCountZero() throws {
        let m = try decode(PlexMetadata.self, """
        {"ratingKey":"1","type":"show","title":"A","Extras":{"size":1,"Metadata":[{"ratingKey":"9","type":"clip","subtype":"featurette"}]}}
        """)
        XCTAssertEqual(PlexTranslator.item(m, libraryName: nil).localTrailerCount, 0)
    }

    /// List answers carry no Extras: unknown stays nil (the hero trailer then
    /// still looks up the title's trailers instead of skipping it).
    func testNoExtrasLeavesTheCountUnknown() throws {
        let m = try decode(PlexMetadata.self, #"{"ratingKey":"1","type":"movie","title":"A"}"#)
        XCTAssertNil(PlexTranslator.item(m, libraryName: nil).localTrailerCount)
    }
}
