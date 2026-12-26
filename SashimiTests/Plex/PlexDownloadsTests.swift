import XCTest
@testable import Sashimi

/// #1221: what may be downloaded from a Plex server, and as what.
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
}
