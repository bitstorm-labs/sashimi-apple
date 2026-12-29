import XCTest
@testable import Sashimi

@MainActor
final class JellyfinClientTests: XCTestCase {

    // MARK: - URL Building Tests

    func testImageURLConstruction() async {
        let client = JellyfinClient.shared
        await client.configure(serverURL: URL(string: "http://localhost:8096")!)

        let imageURL = await client.imageURL(itemId: "test-item-123", imageType: "Primary", maxWidth: 400)

        XCTAssertNotNil(imageURL)
        XCTAssertEqual(imageURL?.host, "localhost")
        XCTAssertEqual(imageURL?.port, 8096)
        XCTAssertTrue(imageURL?.path.contains("test-item-123") ?? false)
        XCTAssertTrue(imageURL?.path.contains("Primary") ?? false)
    }

    func testBuildURLWithPath() async {
        let client = JellyfinClient.shared
        await client.configure(serverURL: URL(string: "https://jellyfin.example.com:443")!)

        let url = await client.buildURL(path: "/Users/Test")

        XCTAssertNotNil(url)
        XCTAssertEqual(url?.scheme, "https")
        XCTAssertEqual(url?.host, "jellyfin.example.com")
        XCTAssertEqual(url?.path, "/Users/Test")
    }

    func testPlaybackURLConstruction() async {
        // A client of its own: left on the shared one, a LAN address outlives
        // the test and later tests' shared-client calls hang on it.
        let client = JellyfinClient()
        await client.configure(serverURL: URL(string: "http://192.168.1.100:8096")!, accessToken: "test-token")

        let playbackURL = await client.getPlaybackURL(
            itemId: "video-123",
            mediaSourceId: "source-456",
            container: "mp4"
        )

        XCTAssertNotNil(playbackURL)
        XCTAssertTrue(playbackURL?.absoluteString.contains("video-123") ?? false)
        XCTAssertTrue(playbackURL?.absoluteString.contains("source-456") ?? false)
    }

    // MARK: - Response Parsing Tests

    func testAuthenticationResultDecoding() throws {
        let json = """
        {
            "AccessToken": "test-access-token-12345",
            "ServerId": "server-456",
            "User": {
                "Id": "user-123",
                "Name": "TestUser"
            }
        }
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        let result = try decoder.decode(AuthenticationResult.self, from: json)

        XCTAssertEqual(result.accessToken, "test-access-token-12345")
        XCTAssertEqual(result.serverId, "server-456")
        XCTAssertEqual(result.user.id, "user-123")
        XCTAssertEqual(result.user.name, "TestUser")
    }

    func testPlaybackInfoResponseDecoding() throws {
        let json = """
        {
            "MediaSources": [
                {
                    "Id": "source-1",
                    "Container": "mkv",
                    "SupportsDirectPlay": true,
                    "SupportsTranscoding": true,
                    "MediaStreams": [
                        {
                            "Type": "Video",
                            "Index": 0,
                            "Codec": "h264",
                            "Width": 1920,
                            "Height": 1080
                        },
                        {
                            "Type": "Audio",
                            "Index": 1,
                            "Codec": "aac",
                            "Language": "eng",
                            "DisplayTitle": "English AAC"
                        }
                    ]
                }
            ]
        }
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        let response = try decoder.decode(PlaybackInfoResponse.self, from: json)

        guard let mediaSources = response.mediaSources else {
            XCTFail("mediaSources should not be nil")
            return
        }

        XCTAssertEqual(mediaSources.count, 1)

        let source = mediaSources[0]
        XCTAssertEqual(source.id, "source-1")
        XCTAssertEqual(source.container, "mkv")
        XCTAssertTrue(source.supportsDirectPlay ?? false)
        XCTAssertEqual(source.mediaStreams?.count, 2)

        let videoStream = source.mediaStreams?.first { $0.type == "Video" }
        XCTAssertNotNil(videoStream)
        XCTAssertEqual(videoStream?.codec, "h264")
        XCTAssertEqual(videoStream?.width, 1920)
        XCTAssertEqual(videoStream?.height, 1080)

        let audioStream = source.mediaStreams?.first { $0.type == "Audio" }
        XCTAssertNotNil(audioStream)
        XCTAssertEqual(audioStream?.language, "eng")
    }

    func testItemsResponseDecoding() throws {
        let json = """
        {
            "Items": [
                {
                    "Id": "item-1",
                    "Name": "Movie 1",
                    "Type": "Movie"
                },
                {
                    "Id": "item-2",
                    "Name": "Movie 2",
                    "Type": "Movie"
                }
            ],
            "TotalRecordCount": 100
        }
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        let response = try decoder.decode(ItemsResponse.self, from: json)

        XCTAssertEqual(response.items.count, 2)
        XCTAssertEqual(response.totalRecordCount, 100)
        XCTAssertEqual(response.items[0].name, "Movie 1")
        XCTAssertEqual(response.items[1].name, "Movie 2")
    }

    func testLibraryViewsDecoding() throws {
        let json = """
        {
            "Items": [
                {
                    "Id": "lib-1",
                    "Name": "Movies",
                    "CollectionType": "movies"
                },
                {
                    "Id": "lib-2",
                    "Name": "TV Shows",
                    "CollectionType": "tvshows"
                }
            ]
        }
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        let response = try decoder.decode(LibraryViewsResponse.self, from: json)

        XCTAssertEqual(response.items.count, 2)
        XCTAssertEqual(response.items[0].id, "lib-1")
        XCTAssertEqual(response.items[0].name, "Movies")
        XCTAssertEqual(response.items[0].collectionType, "movies")
    }

    // MARK: - JellyfinError Tests

    func testInvalidCredentialsErrorDescription() {
        // Wrong password at login must read as a login failure,
        // not "Session expired" (see H3 in #176)
        XCTAssertEqual(JellyfinError.invalidCredentials.errorDescription, "Incorrect username or password.")
        XCTAssertEqual(JellyfinError.sessionExpired.errorDescription, "Session expired. Please sign in again.")
    }

    func testForbiddenErrorDoesNotLookLikeSessionExpiry() {
        XCTAssertEqual(
            JellyfinError.httpError(statusCode: 403).errorDescription,
            "The server denied access to this request."
        )
    }

    // MARK: - PlaybackInfo Non-Playable Type Guard (#345)

    /// PlaybackInfo POSTed with a Series id is a guaranteed Jellyfin 500
    /// (InvalidCastException to IHasMediaSources — seen in production).
    /// The client must refuse locally, before any network call.
    func testGetPlaybackInfoRefusesContainerTypes() async {
        let client = JellyfinClient.shared

        var wrong: [String] = []
        for type in [ItemType.series, .season, .boxSet, .folder, .collectionFolder] {
            do {
                _ = try await client.getPlaybackInfo(itemId: "some-series-id", itemType: type, engine: .avFoundation)
                wrong.append("\(type.rawValue): not refused")
            } catch {
                guard case JellyfinError.nonPlayableItem(let refused) = error else {
                    wrong.append("\(type.rawValue): \(error), not nonPlayableItem")
                    continue
                }
                if refused != type { wrong.append("\(type.rawValue): refused as \(refused.rawValue)") }
            }
        }
        XCTAssertEqual(wrong, [])
    }

    /// Playable types must pass the guard: on an unauthenticated client the
    /// next failure is notConfigured (no userId), proving the type guard did
    /// not trip. `.unknown` stays playable — server types the enum doesn't
    /// model (e.g. "Trailer") are individual videos.
    func testGetPlaybackInfoAllowsPlayableTypes() async {
        let client = JellyfinClient.shared
        await client.configure(serverURL: URL(string: "http://localhost:8096")!)

        var wrong: [String] = []
        for type in [ItemType.movie, .episode, .video, .unknown] {
            do {
                _ = try await client.getPlaybackInfo(itemId: "some-item-id", itemType: type, engine: .avFoundation)
                wrong.append("\(type.rawValue): an unauthenticated client did not throw")
            } catch {
                if case JellyfinError.nonPlayableItem = error {
                    wrong.append("\(type.rawValue): the type guard tripped")
                }
            }
        }
        XCTAssertEqual(wrong, [])
    }

    func testNonPlayableItemErrorDescription() {
        // The refusal must surface as a user-actionable message, not a
        // generic server error.
        XCTAssertEqual(
            JellyfinError.nonPlayableItem(.series).errorDescription,
            "This series can't be played directly. Pick an episode to play."
        )
    }

    // MARK: - Media Segment Type Tests

    func testMediaSegmentTypeRawValues() {
        XCTAssertEqual(MediaSegmentType.intro.rawValue, "Introduction")
        XCTAssertEqual(MediaSegmentType.outro.rawValue, "Credits")
        XCTAssertEqual(MediaSegmentType.preview.rawValue, "Preview")
        XCTAssertEqual(MediaSegmentType.recap.rawValue, "Recap")
    }

    func testMediaSegmentTypeDisplayNames() {
        XCTAssertEqual(MediaSegmentType.intro.displayName, "Intro")
        XCTAssertEqual(MediaSegmentType.outro.displayName, "Credits")
        XCTAssertEqual(MediaSegmentType.preview.displayName, "Preview")
        XCTAssertEqual(MediaSegmentType.recap.displayName, "Recap")
        XCTAssertEqual(MediaSegmentType.unknown.displayName, "Segment")
    }

    // MARK: - Native Media Segments API Tests

    func testNativeMediaSegmentsResponseDecoding() throws {
        // Verbatim shape of GET /MediaSegments/{id} on Jellyfin 12.1 for an
        // episode Intro Skipper 12 analysed (the plugin's own route 404s).
        let json = """
        {
            "Items": [
                {"Id": "01a0abf78acc7f91960b704e150e00fc", "ItemId": "ep-1", "Type": "Intro",
                 "StartTicks": 5280000000, "EndTicks": 6346340000},
                {"Id": "01a0abf78b6c71869c6abefdb7820007", "ItemId": "ep-1", "Type": "Outro",
                 "StartTicks": 28090000000, "EndTicks": 28708270000}
            ],
            "TotalRecordCount": 2,
            "StartIndex": 0
        }
        """.data(using: .utf8)!

        let segments = try JSONDecoder().decode(MediaSegmentsResponse.self, from: json).items.map(\.segment)

        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments[0].id, "01a0abf78acc7f91960b704e150e00fc")
        XCTAssertEqual(segments[0].type, .intro)
        XCTAssertEqual(segments[0].startSeconds, 528, accuracy: 0.0001)
        XCTAssertEqual(segments[0].endSeconds, 634.634, accuracy: 0.0001)
        XCTAssertEqual(segments[1].type, .outro)
        XCTAssertEqual(segments[1].startSeconds, 2809, accuracy: 0.0001)
        XCTAssertEqual(segments[1].endSeconds, 2870.827, accuracy: 0.0001)
    }

    func testNativeMediaSegmentsEmptyResponseDecodes() throws {
        let json = #"{"Items": [], "TotalRecordCount": 0, "StartIndex": 0}"#.data(using: .utf8)!
        let response = try JSONDecoder().decode(MediaSegmentsResponse.self, from: json)
        XCTAssertTrue(response.items.isEmpty)
    }

    func testNativeSegmentTypeMapping() {
        XCTAssertEqual(MediaSegmentType(nativeType: "Intro"), .intro)
        XCTAssertEqual(MediaSegmentType(nativeType: "Outro"), .outro)
        XCTAssertEqual(MediaSegmentType(nativeType: "Recap"), .recap)
        XCTAssertEqual(MediaSegmentType(nativeType: "Preview"), .preview)
        // Not skippable in the player; must not be promoted to a skip type.
        XCTAssertEqual(MediaSegmentType(nativeType: "Commercial"), .unknown)
        XCTAssertEqual(MediaSegmentType(nativeType: "Unknown"), .unknown)
        XCTAssertEqual(MediaSegmentType(nativeType: "SomethingNew"), .unknown)
        // The native names are NOT the legacy raw values — a rawValue lookup
        // would silently turn every native Intro into .unknown.
        XCTAssertNil(MediaSegmentType(rawValue: "Intro"))
        XCTAssertNil(MediaSegmentType(rawValue: "Outro"))
    }

    // MARK: - Intro Skipper Segment Tests (legacy plugin route)

    func testIntroSkipperSegmentDecoding() throws {
        let json = """
        {
            "Start": 0.0,
            "End": 90.5
        }
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        let segment = try decoder.decode(IntroSkipperSegment.self, from: json)

        XCTAssertEqual(segment.start, 0.0, accuracy: 0.001)
        XCTAssertEqual(segment.end, 90.5, accuracy: 0.001)
    }

    // MARK: - Chapter Tests

    func testChapterDecoding() throws {
        let json = """
        {
            "StartPositionTicks": 0,
            "Name": "Chapter 1"
        }
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        let chapter = try decoder.decode(ChapterInfo.self, from: json)

        XCTAssertEqual(chapter.startPositionTicks, 0)
        XCTAssertEqual(chapter.name, "Chapter 1")
    }

    func testChapterStartSeconds() {
        let chapter = ChapterInfo(startPositionTicks: 36_000_000_000, name: "Test Chapter", imageTag: nil)
        XCTAssertEqual(chapter.startSeconds, 3600, accuracy: 0.001) // 1 hour
    }

    // MARK: - Media Source Helper Tests

    func testMediaSourceVideoResolution() throws {
        let json = """
        {
            "Id": "source-1",
            "MediaStreams": [
                {
                    "Type": "Video",
                    "Index": 0,
                    "Codec": "h264",
                    "Width": 3840,
                    "Height": 2160
                }
            ]
        }
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        let source = try decoder.decode(MediaSourceInfo.self, from: json)

        XCTAssertEqual(source.videoResolution, "4K")
        XCTAssertEqual(source.videoCodec, "h264")
    }

    func testMediaSource1080pResolution() throws {
        let json = """
        {
            "Id": "source-1",
            "MediaStreams": [
                {
                    "Type": "Video",
                    "Index": 0,
                    "Height": 1080
                }
            ]
        }
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        let source = try decoder.decode(MediaSourceInfo.self, from: json)

        XCTAssertEqual(source.videoResolution, "1080p")
    }
}
