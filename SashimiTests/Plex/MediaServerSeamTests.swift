import XCTest
@testable import Sashimi

/// The client seam: capability flags per server kind, JellyfinClient's
/// conformance, and the default-argument overloads moved call sites rely on.
/// The overload tests compare each call made through `any MediaServerClient`
/// with the same call made on `JellyfinClient` directly: the requests must be
/// identical, so moving a call site onto the seam never changes Jellyfin.
@MainActor
final class MediaServerSeamTests: XCTestCase {
    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        JellyfinRouteStub.routes["GET /Playback/BitrateTest"] = (200, String(repeating: "0", count: 1_100_000))
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        super.tearDown()
    }

    // MARK: - Capabilities

    private func flags(_ capabilities: ServerCapabilities) -> [String: Bool] {
        var result: [String: Bool] = [:]
        for child in Mirror(reflecting: capabilities).children {
            if let label = child.label, let value = child.value as? Bool { result[label] = value }
        }
        return result
    }

    func testJellyfinCapabilitiesAreAllTrue() {
        let all = flags(.jellyfin)
        XCTAssertEqual(all.count, 19)
        XCTAssertEqual(all.filter { !$0.value }.keys.sorted(), [])
    }

    /// Plex has only adaptive quality (its link is measured too), downloads
    /// and keeping the next episodes.
    func testPlexCapabilitiesAreAllFalseButThree() {
        let all = flags(.plex)
        XCTAssertEqual(all.count, 19)
        XCTAssertEqual(all.filter(\.value).keys.sorted(), ["adaptiveQuality", "downloads", "keepNextEpisodes"])
    }

    // MARK: - JellyfinClient conformance

    func testJellyfinClientIsAMediaServerClient() {
        let client: any MediaServerClient = JellyfinClient()
        XCTAssertEqual(client.kind, .jellyfin)
        XCTAssertEqual(client.capabilities, .jellyfin)
    }

    func testJellyfinSubtitleRequestMatchesTodaysURL() async throws {
        let client: any MediaServerClient = JellyfinClient(
            serverURL: try XCTUnwrap(URL(string: "https://jf.example:8920/base")),
            accessToken: "scoped-tok",
            userId: "u1"
        )
        let built = await client.subtitleRequest(itemId: "i", mediaSourceId: "ms", subtitleIndex: 3)
        let request = try XCTUnwrap(built)
        XCTAssertEqual(request.url?.absoluteString, "https://jf.example:8920/base/Videos/i/i/Subtitles/3/Stream.vtt")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), JellyfinClient.authorizationHeader(token: "scoped-tok"))
        XCTAssertEqual(request.allHTTPHeaderFields?.count, 1, "only the Authorization header")
        XCTAssertEqual(request.httpMethod, "GET")

        let unconfigured: any MediaServerClient = JellyfinClient()
        let none = await unconfigured.subtitleRequest(itemId: "i", mediaSourceId: nil, subtitleIndex: 3)
        XCTAssertNil(none, "no server or token, no request")
    }

    // MARK: - Default-argument overloads (Jellyfin parity)

    /// Every request a fresh scoped client sends while `body` runs, as
    /// "METHOD path?sorted-query body", sorted. Each call gets its own host so
    /// no other client's traffic mixes in.
    private func requests(_ body: (JellyfinClient) async -> Void) async -> [String] {
        let host = "seam-\(UUID().uuidString.lowercased()).example"
        let client = JellyfinClient(
            serverURL: URL(string: "https://\(host)") ?? URL(fileURLWithPath: "/"),
            accessToken: "tok",
            userId: "u1"
        )
        await body(client)
        return JellyfinRouteStub.requests(host: host)
            .filter { $0.path != "/Playback/BitrateTest" }
            .map { request in
                let query = request.query.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
                let body = request.body.map(Self.canonicalJSON) ?? ""
                return "\(request.method) \(request.path)?\(query) \(body)"
            }
            .sorted()
    }

    /// JSON bodies re-serialized with sorted keys: dictionary key order is not
    /// stable between two serializations of the same body.
    nonisolated private static func canonicalJSON(_ data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let sorted = try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys) else {
            return String(bytes: data, encoding: .utf8) ?? data.base64EncodedString()
        }
        return String(bytes: sorted, encoding: .utf8) ?? ""
    }

    private func assertSameRequests(
        _ name: String,
        direct: (JellyfinClient) async -> Void,
        seam: (any MediaServerClient) async -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let viaClient = await requests(direct)
        let viaSeam = await requests { await seam($0) }
        XCTAssertFalse(viaClient.isEmpty, "\(name): the direct call sent nothing", file: file, line: line)
        XCTAssertEqual(viaSeam, viaClient, name, file: file, line: line)
    }

    func testGetItemsShapesSendJellyfinsRequests() async {
        await assertSameRequests("getItems(parentId:includeTypes:sortBy:limit:)") {
            _ = try? await $0.getItems(parentId: "p", includeTypes: [.video], sortBy: "IndexNumber", limit: 100)
        } seam: {
            _ = try? await $0.getItems(parentId: "p", includeTypes: [.video], sortBy: "IndexNumber", limit: 100)
        }
        await assertSameRequests("getItems(parentId:includeTypes:sortBy:limit:isPlayed:)") {
            _ = try? await $0.getItems(
                parentId: "p", includeTypes: [.episode], sortBy: "ParentIndexNumber,IndexNumber", limit: 1, isPlayed: false
            )
        } seam: {
            _ = try? await $0.getItems(
                parentId: "p", includeTypes: [.episode], sortBy: "ParentIndexNumber,IndexNumber", limit: 1, isPlayed: false
            )
        }
        await assertSameRequests("getItems(parentId:includeTypes:sortBy:sortOrder:limit:startIndex:isPlayed:isFavorite:)") {
            _ = try? await $0.getItems(
                parentId: "lib", includeTypes: [.movie], sortBy: "SortName", sortOrder: "Descending",
                limit: 40, startIndex: 80, isPlayed: true, isFavorite: true
            )
        } seam: {
            _ = try? await $0.getItems(
                parentId: "lib", includeTypes: [.movie], sortBy: "SortName", sortOrder: "Descending",
                limit: 40, startIndex: 80, isPlayed: true, isFavorite: true
            )
        }
        await assertSameRequests("getItems(parentId:includeTypes:sortBy:sortOrder:limit:)") {
            _ = try? await $0.getItems(parentId: "c", includeTypes: [.episode], sortBy: "DateCreated", sortOrder: "Descending", limit: 1)
        } seam: {
            _ = try? await $0.getItems(parentId: "c", includeTypes: [.episode], sortBy: "DateCreated", sortOrder: "Descending", limit: 1)
        }
        await assertSameRequests("getItems(parentId:)") {
            _ = try? await $0.getItems(parentId: "p")
        } seam: {
            _ = try? await $0.getItems(parentId: "p")
        }
    }

    func testHomeAndDetailShapesSendJellyfinsRequests() async {
        await assertSameRequests("getNextUp()") { _ = try? await $0.getNextUp() } seam: { _ = try? await $0.getNextUp() }
        await assertSameRequests("getNextUp(limit:)") {
            _ = try? await $0.getNextUp(limit: 50)
        } seam: {
            _ = try? await $0.getNextUp(limit: 50)
        }
        await assertSameRequests("getResumeItems()") {
            _ = try? await $0.getResumeItems()
        } seam: {
            _ = try? await $0.getResumeItems()
        }
        await assertSameRequests("getContinueWatching()") {
            _ = try? await $0.getContinueWatching()
        } seam: {
            _ = try? await $0.getContinueWatching()
        }
        await assertSameRequests("getRecentlyPlayedEpisodes()") {
            _ = try? await $0.getRecentlyPlayedEpisodes()
        } seam: {
            _ = try? await $0.getRecentlyPlayedEpisodes()
        }
        await assertSameRequests("getLatestMedia(parentId:limit:groupItems:)") {
            _ = try? await $0.getLatestMedia(parentId: "lib", limit: 10, groupItems: false)
        } seam: {
            _ = try? await $0.getLatestMedia(parentId: "lib", limit: 10, groupItems: false)
        }
        await assertSameRequests("getLatestMedia(parentId:limit:includeWatched:collectionType:)") {
            _ = try? await $0.getLatestMedia(parentId: "lib", limit: 24, includeWatched: true, collectionType: "tvshows")
        } seam: {
            _ = try? await $0.getLatestMedia(parentId: "lib", limit: 24, includeWatched: true, collectionType: "tvshows")
        }
        await assertSameRequests("getEpisodes(seriesId:)") {
            _ = try? await $0.getEpisodes(seriesId: "s")
        } seam: {
            _ = try? await $0.getEpisodes(seriesId: "s")
        }
        await assertSameRequests("search(query:)") {
            _ = try? await $0.search(query: "alien")
        } seam: {
            _ = try? await $0.search(query: "alien")
        }
    }

    func testPlaybackInfoShapeSendsJellyfinsRequest() async {
        JellyfinRouteStub.routes["POST /Items/ep1/PlaybackInfo"] = (200, #"{"MediaSources":[]}"#)
        await assertSameRequests("getPlaybackInfo(itemId:itemType:engine:)") {
            _ = try? await $0.getPlaybackInfo(itemId: "ep1", itemType: .episode, engine: .avFoundation)
        } seam: {
            _ = try? await $0.getPlaybackInfo(itemId: "ep1", itemType: .episode, engine: .avFoundation)
        }
    }

    func testImageURLShapesMatchJellyfin() throws {
        let jellyfin = JellyfinClient()
        let seam: any MediaServerClient = jellyfin
        let saved = UserDefaults.standard.object(forKey: "serverURL")
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: "serverURL") } else {
                UserDefaults.standard.removeObject(forKey: "serverURL")
            }
        }
        UserDefaults.standard.set("https://jf.example:8920/base", forKey: "serverURL")

        XCTAssertEqual(seam.syncImageURL(itemId: "i"), jellyfin.syncImageURL(itemId: "i"))
        XCTAssertEqual(
            seam.syncImageURL(itemId: "i", imageType: "Backdrop", maxWidth: 1920, tag: "t"),
            jellyfin.syncImageURL(itemId: "i", imageType: "Backdrop", maxWidth: 1920, tag: "t")
        )
        XCTAssertEqual(
            try XCTUnwrap(seam.syncImageURL(itemId: "i")).absoluteString,
            "https://jf.example:8920/base/Items/i/Images/Primary?maxWidth=400"
        )
        XCTAssertEqual(seam.personImageURL(personId: "p"), jellyfin.personImageURL(personId: "p"))
        XCTAssertEqual(
            seam.personImageURL(personId: "p", maxWidth: 200, tag: "t"),
            jellyfin.personImageURL(personId: "p", maxWidth: 200, tag: "t")
        )
    }

    // MARK: - Fake

    func testFakeRecordsForwardedDefaults() async throws {
        let fake = FakeMediaServerClient(kind: .plex)
        let client: any MediaServerClient = fake
        XCTAssertEqual(client.kind, .plex)
        XCTAssertEqual(client.capabilities, .plex)
        _ = try await client.getItems(parentId: "p", includeTypes: [.episode], sortBy: "IndexNumber", limit: 1, isPlayed: false)
        _ = try await client.getNextUp()
        _ = try await client.getResumeItems()
        _ = try await client.search(query: "q")
        _ = try await client.getPlaybackInfo(itemId: "i", itemType: .movie, engine: .avFoundation)
        let calls = await fake.calls
        XCTAssertEqual(calls, [
            "getItems(parentId:p includeTypes:[Episode] sortBy:IndexNumber sortOrder:Ascending limit:1 startIndex:0 "
                + "isPlayed:false isFavorite:nil isResumable:nil personId:nil)",
            "getNextUp(seriesId:nil limit:50)",
            "getResumeItems(limit:20)",
            "search(query:q limit:50)",
            "getPlaybackInfo(itemId:i itemType:Movie engine:avFoundation maxBitrate:nil maxWidth:nil "
                + "forceDirectPlay:false forceTranscode:false allowVideoStreamCopy:true allowAudioStreamCopy:true tracks:nil)"
        ])
    }

    func testFakeCannedResultsAreSettableFromATest() async throws {
        let fake = FakeMediaServerClient(kind: .plex)
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"12","Name":"Pilot","Type":"Episode"}"#.utf8))
        await fake.configure {
            $0.itemsResponse = ItemsResponse(items: [item], totalRecordCount: 7)
            $0.items["12"] = item
            $0.error = nil
        }
        let client: any MediaServerClient = fake
        let response = try await client.getItems(parentId: "p")
        XCTAssertEqual(response.totalRecordCount, 7)
        XCTAssertEqual(response.items.map(\.id), ["12"])
        let fetched = try await client.getItem(itemId: "12")
        XCTAssertEqual(fetched.name, "Pilot")

        await fake.configure { $0.error = FakeMediaServerClient.Failure() }
        do {
            _ = try await client.getItem(itemId: "12")
            XCTFail("a configured error is thrown")
        } catch {
            XCTAssertTrue(error is FakeMediaServerClient.Failure)
        }
    }
}
