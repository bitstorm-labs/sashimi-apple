import XCTest
@testable import Sashimi

/// PR 1 fix wave item 3: every Plex client shares one ephemeral URLSession
/// instead of building (and never invalidating) one per client.
@MainActor
final class PlexSharedSessionTests: XCTestCase {
    override func tearDown() {
        PlexHTTP.testURLProtocolClasses = []
        super.tearDown()
    }

    private func client(_ id: String) throws -> PlexClient {
        PlexClient(
            serverID: id, baseURL: try XCTUnwrap(URL(string: "https://plex.example:32400")), token: "t",
            accountUUID: "account-uuid", machineIdentifier: "machine-\(id)"
        )
    }

    func testPlexClientsShareOneSession() async throws {
        let firstSession = await try client("a").session
        let secondSession = await try client("b").session
        XCTAssertTrue(firstSession === secondSession, "one session for every Plex client")
    }

    func testPlexTVClientAndProbesUseTheSameSession() async throws {
        let clientSession = await try client("a").session
        XCTAssertTrue(PlexTVClient(accountToken: "account").session === clientSession)
        XCTAssertTrue(PlexHTTP.session === clientSession)
    }

    /// Stub classes stay injectable: a new set gets its own session, and the
    /// same set gets the same one back.
    func testTestProtocolClassesStillApply() async throws {
        let plain = PlexHTTP.session
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
        let stubbed = PlexHTTP.session
        XCTAssertFalse(plain === stubbed)
        XCTAssertTrue(stubbed === PlexHTTP.session)
        let classes = stubbed.configuration.protocolClasses ?? []
        XCTAssertTrue(classes.first.map { $0 == JellyfinRouteStub.self } ?? false)
        let clientSession = await try client("a").session
        XCTAssertTrue(clientSession === stubbed, "a client made under the stub uses it")
    }
}
