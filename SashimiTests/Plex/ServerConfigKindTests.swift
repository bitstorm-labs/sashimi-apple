import XCTest
@testable import Sashimi

final class ServerConfigKindTests: XCTestCase {
    private func plexInfo(machine: String = "m1", account: String = "acct1") -> PlexServerInfo {
        PlexServerInfo(
            machineIdentifier: machine,
            accountUUID: account,
            isOwned: false,
            sourceTitle: "Shared by owner",
            connections: [
                PlexConnectionInfo(uri: URL(string: "http://192.0.2.10:32400")!, isLocal: true, isRelay: false),
                PlexConnectionInfo(uri: URL(string: "https://plex.example:32400")!, isLocal: false, isRelay: false),
                PlexConnectionInfo(uri: URL(string: "https://relay.plex.example")!, isLocal: false, isRelay: true)
            ],
            lastGoodURI: URL(string: "http://192.0.2.10:32400")
        )
    }

    private func plexServer(id: String = "p1", machine: String = "m1", account: String = "acct1") -> ServerConfig {
        ServerConfig(
            id: id,
            name: "Plex",
            url: URL(string: "http://192.0.2.10:32400")!,
            username: "owner",
            userId: account,
            kind: .plex,
            plex: plexInfo(machine: machine, account: account)
        )
    }

    func testLegacyServerJSONDecodesAsJellyfin() throws {
        let json = #"[{"id":"1","name":"Home","url":"https://jf.example","username":"u","userId":"x"}]"#
        let servers = try JSONDecoder().decode([ServerConfig].self, from: Data(json.utf8))
        XCTAssertEqual(servers.first?.kind, .jellyfin)
        XCTAssertNil(servers.first?.plex)
    }

    func testAliasedLegacyServerKeepsNameOverride() throws {
        let json = #"[{"id":"1","name":"Home","nameOverride":"Den","url":"https://jf.example","username":"u","userId":"x"}]"#
        let servers = try JSONDecoder().decode([ServerConfig].self, from: Data(json.utf8))
        XCTAssertEqual(servers.first?.nameOverride, "Den")
        XCTAssertEqual(servers.first?.displayName, "Den")
    }

    func testPlexServerRoundTrips() throws {
        let original = plexServer()
        let data = try JSONEncoder().encode([original])
        let decoded = try JSONDecoder().decode([ServerConfig].self, from: data)
        XCTAssertEqual(decoded, [original])
        XCTAssertEqual(decoded.first?.kind, .plex)
        XCTAssertEqual(decoded.first?.plex?.connections.map(\.isRelay), [false, false, true])
        XCTAssertEqual(decoded.first?.plex?.connections.first?.uri.absoluteString, "http://192.0.2.10:32400")
    }

    func testJellyfinServerRoundTripsWithoutPlexFields() throws {
        let original = ServerConfig(id: "1", name: "Home", url: URL(string: "https://jf.example")!, username: "u", userId: "x")
        let decoded = try JSONDecoder().decode(ServerConfig.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.kind, .jellyfin)
    }

    func testIsSamePlexServerMatchesMachineAndAccount() {
        let base = plexServer(id: "a")
        XCTAssertTrue(base.isSamePlexServer(plexServer(id: "b")))
        XCTAssertFalse(base.isSamePlexServer(plexServer(id: "b", account: "acct2")), "same machine, other account")
        XCTAssertFalse(base.isSamePlexServer(plexServer(id: "b", machine: "m2")), "same account, other machine")
        let jelly = ServerConfig(id: "j", name: "J", url: URL(string: "https://jf.example")!, username: "u", userId: "x")
        XCTAssertFalse(base.isSamePlexServer(jelly))
        XCTAssertFalse(jelly.isSamePlexServer(jelly))
    }
}
