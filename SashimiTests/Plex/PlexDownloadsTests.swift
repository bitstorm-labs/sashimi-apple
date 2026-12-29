import XCTest
@testable import Sashimi

/// #1221: what may be downloaded from a Plex server, and as what.
@MainActor
final class PlexDownloadsTests: XCTestCase {
    private let suite = "PlexDownloadsTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard
    private let movie = "47673"

    override func setUpWithError() throws {
        try super.setUpWithError()
        JellyfinRouteStub.reset()
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
        JellyfinRouteStub.routes["GET /library/metadata/47673"] = (200, try body("metadata-movie"))
        JellyfinRouteStub.routes["GET /library/sections"] = (200, try body("sections"))
        JellyfinRouteStub.routes["GET /api/v2/user"] = (200, try body("user"))
    }

    override func tearDown() {
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func body(_ fixture: String) throws -> String {
        try XCTUnwrap(String(bytes: PlexFixture.load(fixture), encoding: .utf8))
    }

    private func client() throws -> PlexClient {
        PlexClient(
            serverID: "server-1", baseURL: try XCTUnwrap(URL(string: "https://plex.example:32400")), token: "server-token",
            accountUUID: "account-uuid", machineIdentifier: "machine-1", defaults: defaults
        )
    }

    private func downloadable(_ pass: PlexPass) async throws -> PlexDownloadable {
        let client = try client()
        return try await client.downloadable(movie, libraries: { try await client.libraries() }, plexPass: { pass })
    }

    private func refusal(pass: PlexPass = .active) async throws -> PlexDownloadRefusal? {
        do {
            _ = try await downloadable(pass)
            return nil
        } catch let refusal as PlexDownloadRefusal {
            return refusal
        }
    }

    /// The recorded list says `allowSync: false` around libraries that allow
    /// it: only the library's own answer counts.
    func testAnAllowedTitleGivesItsFile() async throws {
        let client = try client()
        let title = try await client.downloadable(movie, libraries: { try await client.libraries() }, plexPass: { .active })
        XCTAssertEqual(title.source.id, "83566")
        XCTAssertEqual(title.source.container, "mkv")

        let made = await client.fileRequest(title.filePath)
        let request = try XCTUnwrap(made)
        XCTAssertEqual(request.url?.absoluteString,
                       "https://plex.example:32400/library/parts/83566/1700000000/file.mkv?download=1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "server-token")
    }

    /// The title itself still says `allowSync: true`.
    func testALibraryWithDownloadsOffRefuses() async throws {
        let off = try body("sections").replacingOccurrences(of: "\"allowSync\": true", with: "\"allowSync\": false")
        JellyfinRouteStub.routes["GET /library/sections"] = (200, off)
        let answer = try await refusal()
        XCTAssertEqual(answer, .ownerForbids)
    }

    /// No answer about the library, or no such library, is not a yes.
    func testNoAnswerAboutTheLibraryRefuses() async throws {
        let sections = try body("sections")
        for answer in [
            sections.replacingOccurrences(of: "\"allowSync\": true,", with: ""),
            sections.replacingOccurrences(of: "\"key\": \"1\"", with: "\"key\": \"9\"")
        ] {
            JellyfinRouteStub.routes["GET /library/sections"] = (200, answer)
            let refusal = try await refusal()
            XCTAssertEqual(refusal, .unclear)
        }
    }

    func testAnAccountWithoutPlexPassIsRefused() async throws {
        let without = try await refusal(pass: .none)
        XCTAssertEqual(without, .needsPlexPass)
        let unknown = try await refusal(pass: .unknown)
        XCTAssertEqual(unknown, .unclear)
    }

    /// No answer at all is for later, not a no.
    func testAServerThatDoesNotAnswerIsNotARefusal() async throws {
        JellyfinRouteStub.transportFailures = ["GET /library/sections"]
        do {
            _ = try await downloadable(.active)
            XCTFail("it has no answer to give")
        } catch {
            XCTAssertEqual(error as? PlexError, .network)
        }
    }

    /// Another account's Plex Pass says nothing about this viewer, and its
    /// token isn't asked about.
    @MainActor
    func testOnlyTheViewersOwnAccountCounts() async throws {
        let account = FakePlexAccount(token: "account-token")
        let own = try await PlexPass.ofViewer("account-uuid", account: account)
        XCTAssertEqual(own, .active)
        JellyfinRouteStub.reset()
        let other = try await PlexPass.ofViewer("somebody-else", account: account)
        XCTAssertEqual(other, .unknown)

        do {
            _ = try await PlexPass.ofViewer("account-uuid", account: FakePlexAccount())
            XCTFail("nobody is signed in")
        } catch {
            XCTAssertEqual(error as? PlexError, .notSignedIn)
        }
    }

    /// The watched marks of a page of downloads come in one request.
    func testSeveralTitlesAreAskedForAtOnce() async throws {
        JellyfinRouteStub.routes["GET /library/metadata/47673,9"] = (200, try body("metadata-movie"))
        let items = try await client().items([movie, "9"])
        XCTAssertEqual(items.map(\.id), [movie])
        XCTAssertNotNil(items.first?.userData)
    }

    func testPlexPassIsReadFromTheAccount() async throws {
        let account = PlexTVClient(accountToken: "account-token", defaults: defaults)
        let recorded = try body("user")
        for (answer, expected) in [
            (recorded, .active),
            (recorded.replacingOccurrences(of: "\"active\": true", with: "\"active\": false"), .none),
            (recorded.replacingOccurrences(of: "\"active\": true,", with: ""), .unknown)
        ] as [(String, PlexPass)] {
            JellyfinRouteStub.routes["GET /api/v2/user"] = (200, answer)
            let pass = try await account.plexPass()
            XCTAssertEqual(pass, expected)
        }
    }

    // MARK: - The server's download queue

    private func answer(_ container: String) -> (Int, String) { (200, #"{"MediaContainer":\#(container)}"#) }

    /// What a real server took. A subtitle it may only draw into the picture is never asked for.
    func testPreparingAVideo() async throws {
        JellyfinRouteStub.routes["POST /downloadQueue"] = answer(#"{"DownloadQueue":[{"id":4,"itemCount":0}]}"#)
        JellyfinRouteStub.routes["POST /downloadQueue/4/add"] = answer(#"{"AddedQueueItems":[{"key":"/library/metadata/47673","id":31}]}"#)
        let client = try client()
        var wrong: [String] = []
        for limits in [nil, PlexDownloadLimits(bitsPerSecond: 8_000_000, width: 1280)] {
            JellyfinRouteStub.recorded = []
            let made = limits == nil ? "original" : "made smaller"
            let entry = try await client.addDownload(movie, limits: limits, withSubtitle: limits == nil)
            if entry != PlexDownloadEntry(queue: 4, item: 31) { wrong.append("\(made): entry \(entry)") }

            let request = try XCTUnwrap(JellyfinRouteStub.requests("POST", "/downloadQueue/4/add").last)
            let expected: [String: String?] = [
                "keys": "/library/metadata/47673", "subtitles": limits == nil ? "embedded" : "none",
                "videoBitrate": limits == nil ? nil : "8000", "videoResolution": limits == nil ? nil : "1280x720",
                "X-Plex-Token": nil
            ]
            for (name, value) in expected where request.query[name] != value {
                wrong.append("\(made): \(name) \(request.query[name] ?? "nothing")")
            }
            let profile = try XCTUnwrap(request.headers["X-Plex-Client-Profile-Extra"])
            if !profile.contains("subtitleCodec=mov_text") { wrong.append("\(made): no text subtitles") }
            // Made smaller, never as HEVC.
            if profile.contains("hevc") != (limits == nil) { wrong.append("\(made): HEVC") }
        }
        XCTAssertEqual(wrong, [])
    }

    func testHowFarAVideoIs() async throws {
        let client = try client()
        let entry = PlexDownloadEntry(queue: 4, item: 31)
        for (status, expected) in [
            ("deciding", .preparing), ("waiting", .preparing), ("processing", .preparing),
            ("available", .ready), ("error", .gone), ("expired", .gone)
        ] as [(String, PlexDownloadState)] {
            JellyfinRouteStub.routes["GET /downloadQueue/4/items/31"] = answer(#"{"DownloadQueueItem":[{"id":31,"status":"\#(status)"}]}"#)
            let state = try await client.state(of: entry)
            XCTAssertEqual(state, expected, status)
        }
        JellyfinRouteStub.routes["GET /downloadQueue/4/items/31"] = (404, "")
        let missing = try await client.state(of: entry)
        XCTAssertEqual(missing, .gone)
    }

    /// Only a text subtitle inside the file, and only the viewer's own choice.
    func testTheChosenSubtitle() async throws {
        let recorded = try body("metadata-movie")
        var wrong: [String] = []
        for (chosen, expected) in [(nil, nil), (442533, 442533), (1442534, nil), (1442535, nil)] as [(Int?, Int?)] {
            var answer = recorded
            if let chosen { answer = recorded.replacingOccurrences(of: "\"id\": \(chosen),", with: "\"id\": \(chosen), \"selected\": true,") }
            JellyfinRouteStub.routes["GET /library/metadata/47673"] = (200, answer)
            let title = try await downloadable(.active)
            if title.chosenSubtitle?.index != expected { wrong.append("\(chosen ?? 0): chose \(title.chosenSubtitle?.index ?? 0)") }
            // Nothing to ask once a text subtitle is chosen; an image can't come along.
            let choices = try await client().subtitlesToChoose(movie).map(\.index)
            if choices != (chosen == nil || chosen == 1442534 ? [442532, 442533] : []) { wrong.append("\(chosen ?? 0): offered \(choices)") }
        }
        XCTAssertEqual(wrong, [])
    }
}
