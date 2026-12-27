import XCTest
@testable import Sashimi

/// Discovery is a network protocol, so the useful tests come in two halves:
/// pure parsing that always runs, and one live probe that skips when there is
/// no Jellyfin on the LAN (same pattern as KeychainHelperTests, which skips
/// when the simulator keychain is unavailable).
final class ServerDiscoveryTests: XCTestCase {

    // MARK: - Advertised address parsing

    func testPortIsTakenFromAdvertisedAddress() {
        XCTAssertEqual(ServerDiscovery.port(fromAdvertised: "http://192.168.1.10:8096"), 8096)
        XCTAssertEqual(ServerDiscovery.port(fromAdvertised: "HTTP://jelly.example.com:9096"), 9096)
    }

    func testPortIsParsedWhenSchemeIsMissing() {
        // Jellyfin's reply is not guaranteed to include a scheme.
        XCTAssertEqual(ServerDiscovery.port(fromAdvertised: "192.168.1.10:9096"), 9096)
    }

    func testPortIsNilWhenAbsentSoCallerCanDefault() {
        // No port means the caller falls back to 8096 rather than guessing.
        XCTAssertNil(ServerDiscovery.port(fromAdvertised: "http://192.168.1.10"))
        XCTAssertNil(ServerDiscovery.port(fromAdvertised: "jellyfin.example.com"))
        XCTAssertNil(ServerDiscovery.port(fromAdvertised: nil))
    }

    /// The address made from it is http, which a port for https doesn't speak.
    func testAPortForHttpsIsNotUsed() {
        XCTAssertNil(ServerDiscovery.port(fromAdvertised: "https://jelly.example.com:8920"))
        XCTAssertNil(ServerDiscovery.port(fromAdvertised: "HTTPS://jelly.example.com:8920"))
        XCTAssertNil(ServerDiscovery.port(fromAdvertised: "http://jelly.example.com:0"))
        XCTAssertNil(ServerDiscovery.port(fromAdvertised: "http://jelly.example.com:99999"))
        XCTAssertEqual(answer(address: "https://jelly.example.com:8920")?.url?.absoluteString, "http://192.168.1.20:8096")
    }

    // MARK: - What is listed

    private func answer(_ id: String = "one", _ name: String = "Home", address: String? = nil, from: String = "192.168.1.20") -> ServerDiscovery.DiscoveredServer? {
        let reply = ["Id": id, "Name": name].merging(address.map { ["Address": $0] } ?? [:]) { $1 }
        return (try? JSONEncoder().encode(reply)).flatMap { ServerDiscovery.server(fromReply: $0, sourceIP: from) }
    }

    func testAServerIsWhereItsAnswerCameFrom() {
        let server = answer(address: "http://jelly.example.com:9096/base")
        XCTAssertEqual(server?.url?.absoluteString, "http://192.168.1.20:9096")
        XCTAssertEqual(server?.serverID, "one")
        XCTAssertNil(answer("  "), "not Jellyfin's answer")
    }

    func testANameIsShownOnOnePlainLine() {
        XCTAssertEqual(answer("one", " Living\n\n Room\u{202E}\t")?.name, "Living Room")
        XCTAssertEqual(answer("one", "\u{200B}\n")?.name, "Jellyfin")
        XCTAssertEqual(answer("one", String(repeating: "a", count: 500))?.name.count, 60)
        XCTAssertEqual(answer("one", "リビング 🍣")?.name, "リビング 🍣")
    }

    /// A server set up as a copy of another has the same server ID.
    func testEachAddressIsListedOnce() throws {
        var found: [ServerDiscovery.DiscoveredServer] = []
        for (id, address) in [("one", "192.168.1.20"), ("one", "192.168.1.21"), ("two", "192.168.1.20")] {
            ServerDiscovery.add(try XCTUnwrap(answer(id, from: address)), to: &found)
        }
        XCTAssertEqual(found.map(\.id), ["192.168.1.20:8096", "192.168.1.21:8096"])

        for last in 30..<90 { ServerDiscovery.add(try XCTUnwrap(answer(from: "192.168.1.\(last)")), to: &found) }
        XCTAssertEqual(found.count, ServerDiscovery.maxServers)
    }

    // MARK: - Servers with the same name

    private func saved(
        _ name: String, _ address: String, id: String? = nil, alias: String? = nil, kind: ServerKind = .jellyfin
    ) throws -> ServerConfig {
        ServerConfig(id: UUID().uuidString, name: name, url: try XCTUnwrap(URL(string: address)), username: "me", userId: "u",
                     nameOverride: alias, kind: kind, jellyfinID: id)
    }

    private func notes(_ server: ServerDiscovery.DiscoveredServer?, found: [ServerDiscovery.DiscoveredServer?] = [], saved: [ServerConfig]) throws -> [String] {
        let server = try XCTUnwrap(server)
        return server.notes(found: [server] + found.compactMap { $0 }, saved: saved)
    }

    func testANameNobodyElseHasNeedsNoNote() throws {
        XCTAssertEqual(try notes(answer(), found: [answer("two", "Attic", from: "192.168.1.21")], saved: [saved("Cabin", "https://cabin.example")]), [])
    }

    func testServersFoundWithOneNameSaySo() throws {
        let note = "Another server here has the same name"
        XCTAssertEqual(try notes(answer(), found: [answer("two", "home", from: "192.168.1.21")], saved: []), [note])
        XCTAssertEqual(try notes(answer(), found: [answer("one", "Home", from: "192.168.1.21")], saved: []), [note])
    }

    func testAServerNamedLikeASavedOneSaysWhereThatIs() throws {
        let note = "Same name as your saved server at jelly.example.com"
        // The saved server at home, or one saved before its server ID was kept.
        XCTAssertEqual(try notes(answer(), saved: [saved("Home", "https://jelly.example.com", id: "one")]), [note])
        XCTAssertEqual(try notes(answer(), saved: [saved("Home", "https://jelly.example.com")]), [note])
        XCTAssertEqual(try notes(answer(), saved: [saved("jellyfin", "https://jelly.example.com", alias: "home")]), [note])
        XCTAssertEqual(try notes(answer(), saved: [saved("Home", "https://jelly.example.com", id: "two")]), [note + ", but a different server"])
        XCTAssertEqual(try notes(answer(), saved: [saved("Home", "https://me:secret@jelly.example.com")]), [note])
    }

    func testASavedServerAtTheSameAddressNeedsNoNoteUnlessItIsAnother() throws {
        XCTAssertEqual(try notes(answer(), saved: [saved("Home", "http://192.168.1.20:8096/", id: "one")]), [])
        XCTAssertEqual(try notes(answer(), saved: [saved("Home", "http://192.168.1.20:8096")]), [])
        // The one it is counts, not the other of that name.
        XCTAssertEqual(try notes(answer(), saved: [saved("Home", "https://jelly.example.com", id: "two"), saved("Home", "http://192.168.1.20:8096", id: "one")]), [])
        XCTAssertEqual(
            try notes(answer(), saved: [saved("Home", "http://192.168.1.20:8096", id: "two")]),
            ["Same name and address as your saved server, but a different server"])
    }

    func testAServerNamedLikeASavedPlexServerSaysSo() throws {
        XCTAssertEqual(try notes(answer(), saved: [saved("Home", "https://plex.example", kind: .plex)]), ["Same name as your saved Plex server"])
    }

    // MARK: - Live probe

    /// Broadcasts on the real network and asserts we can parse a real reply.
    ///
    /// Skips when nothing answers, so CI (which has no Jellyfin) stays green
    /// while a developer on the same LAN as a server gets real coverage. This
    /// is the test that would have caught the original defect: the Bonjour
    /// implementation could never have passed it, because Jellyfin advertises
    /// no `_jellyfin._tcp` service.
    @MainActor
    func testDiscoveryFindsAServerOnTheLocalNetwork() async throws {
        let discovery = ServerDiscovery()
        discovery.startDiscovery()

        // startDiscovery's probe window is 3s; give it headroom.
        let deadline = Date().addingTimeInterval(8)
        while discovery.isSearching, Date() < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }

        try XCTSkipUnless(
            !discovery.discoveredServers.isEmpty,
            "No Jellyfin server answered the UDP broadcast on this network - skipping the live half."
        )

        let server = try XCTUnwrap(discovery.discoveredServers.first)
        XCTAssertFalse(server.serverID.isEmpty)
        XCTAssertFalse(server.name.isEmpty)
        XCTAssertFalse(server.address.isEmpty)
        XCTAssertGreaterThan(server.port, 0)

        // The address must be the responder's source IP, not the advertised
        // public hostname - that is what makes the URL usable on the LAN.
        let url = try XCTUnwrap(server.url)
        XCTAssertEqual(url.scheme, "http")
        XCTAssertTrue(
            server.address.allSatisfy { $0.isNumber || $0 == "." },
            "Expected a dotted-quad source IP, got \(server.address)"
        )
    }

    @MainActor
    func testRepeatedProbesDoNotDuplicateTheSameServer() async throws {
        let discovery = ServerDiscovery()

        discovery.startDiscovery()
        var deadline = Date().addingTimeInterval(8)
        while discovery.isSearching, Date() < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
        try XCTSkipUnless(!discovery.discoveredServers.isEmpty, "No server on this network - skipping.")
        let firstCount = discovery.discoveredServers.count

        discovery.startDiscovery()
        deadline = Date().addingTimeInterval(8)
        while discovery.isSearching, Date() < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }

        XCTAssertEqual(discovery.discoveredServers.count, firstCount,
                       "A second probe must not stack duplicates")
    }
}
