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
        XCTAssertEqual(answer(address: "https://jelly.example.com:8920")?.url.absoluteString, "http://192.168.1.20:8096")
    }

    // MARK: - What is listed

    private func answer(_ id: String = "one", _ name: String = "Home", address: String? = nil, from: String = "192.168.1.20") -> ServerDiscovery.DiscoveredServer? {
        let reply = ["Id": id, "Name": name].merging(address.map { ["Address": $0] } ?? [:]) { $1 }
        return (try? JSONEncoder().encode(reply)).flatMap { ServerDiscovery.server(fromReply: $0, sourceIP: from) }
    }

    func testAServerIsWhereItsAnswerCameFrom() {
        let server = answer(address: "http://jelly.example.com:9096/base")
        XCTAssertEqual(server?.url.absoluteString, "http://192.168.1.20:9096/base")
        XCTAssertEqual(server?.id, "192.168.1.20:9096/base", "the base path is part of where it is, and shown")
        XCTAssertEqual(server?.serverID, "one")
        XCTAssertNil(answer("  "), "not Jellyfin's answer")
    }

    func testOnlyAPlainBasePathIsKept() {
        func path(_ path: String) -> String? { answer(address: "http://jelly.example.com:8096" + path)?.url.path }
        XCTAssertEqual(path("/jellyfin/"), "/jellyfin")
        XCTAssertEqual(path("/media/jelly-fin_2.0~"), "/media/jelly-fin_2.0~")
        XCTAssertEqual(path("/jellyfin?key=1#top"), "/jellyfin")
        XCTAssertEqual(path("/" + String(repeating: "a", count: 99))?.count, 100)
        XCTAssertEqual(answer(address: "jelly.example.com/jellyfin")?.id, "192.168.1.20:8096/jellyfin")
        for odd in ["", "/", "//", "/a//b", "/../x", "/a/./b", "/a%2Fb", "/a%20b", "/a@b", "/a:b", "/дом", "/a;b", "/" + String(repeating: "a", count: 100)] {
            XCTAssertEqual(path(odd), "", odd)
        }
    }

    /// Where it is comes from the sender, whatever the answer has in it.
    func testTheAddressIsTheSendersWhateverTheAnswerSays() throws {
        for (said, path) in [
            ("http:@else.example", ""), ("http:9@else.example#://", ""), ("http:/@else.example/x", ""), ("http:else.example", ""),
            ("http:///else.example/x", ""), ("//else.example/x", ""), ("http://jelly.example.com//else.example/x", ""),
            ("http:\\\\else.example\\x", ""), ("http://jelly.example.com\\@else.example", ""), ("http://jelly.example.com/\\else.example", ""),
            ("http://jelly.example.com/%40else.example", ""), ("http://jelly.example.com%40else.example", ""),
            ("http://jelly.example.com/%2Felse.example", ""), ("http://jelly.example.com%2Felse.example", ""),
            (" http:@else.example", ""), ("http: @else.example", ""), ("http://jelly.example.com/ @else.example", ""), ("@else.example", ""),
            ("http://:8096@else.example", ""), ("http://", ""), ("http://?x", ""), ("http://#x", ""),
            ("http://[::1]:8096@else.example/x", "/x"), ("http://[::1", ""), ("[::1]@else.example", ""),
            ("http://[fe80::1]/jellyfin", "/jellyfin"), ("http://me:secret@jelly.example.com/jellyfin?a=@else.example#/x", "/jellyfin")
        ] {
            let server = try XCTUnwrap(answer(address: said), said)
            XCTAssertEqual(server.url.absoluteString, "http://192.168.1.20:8096" + path, said)
            XCTAssertEqual(server.url.host, "192.168.1.20", said)
            XCTAssertEqual("http://" + server.id, server.url.absoluteString, said)
        }
    }

    func testOnlyAPlainAddressMakesAServer() {
        func url(_ address: String, _ path: String = "") -> String? {
            ServerDiscovery.DiscoveredServer(serverID: "one", name: "Home", address: address, port: 8096, path: path)?.url.absoluteString
        }
        XCTAssertEqual(url("192.168.1.20", "/jellyfin"), "http://192.168.1.20:8096/jellyfin")
        for path in ["@else.example", "jellyfin", ":9@else.example", "?a", "#a", "/a?b", "/a#b", "/a b"] { XCTAssertNil(url("192.168.1.20", path), path) }
        for address in ["", "me@192.168.1.20", "192.168.1.20/x", "192.168.1.20#", "192.168.1.20 "] { XCTAssertNil(url(address), address) }
    }

    // MARK: - Who is listened to

    private func taken(from senders: [(name: String, address: String, port: Int)], on networks: [LocalSubnet]) -> [String] {
        var found: [ServerDiscovery.DiscoveredServer] = []
        for sender in senders {
            let reply = #"{"Id":"one","Name":"\#(sender.name)","Address":"http://jelly.example.com:\#(sender.port)"}"#
            ServerDiscovery.take(Data(reply.utf8), from: sender.address, on: networks, to: &found)
        }
        return found.map(\.name)
    }

    func testOnlyThisDevicesOwnNetworksAreListenedTo() {
        let senders = [
            ("Home", "192.168.1.20", 8096), ("Next door", "192.168.2.20", 8096), ("Far", "203.0.113.5", 8096), ("Office", "10.1.200.9", 8096)
        ]
        let home = LocalSubnet(address: 0xC0A8_012A, mask: 0xFFFF_FF00) // 192.168.1.42/24
        let office = LocalSubnet(address: 0x0A01_0105, mask: 0xFFFF_0000) // 10.1.1.5/16
        XCTAssertEqual(taken(from: senders, on: [home]), ["Home"])
        XCTAssertEqual(taken(from: senders, on: [home, office]), ["Home", "Office"])
        // The system didn't say which networks those are.
        XCTAssertEqual(taken(from: senders, on: []), ["Home", "Next door", "Office"])
    }

    func testOneMachineLeavesRoomForTheOthers() {
        let senders = (0..<30).map { ("Server \($0)", "192.168.1.20", 9000 + $0) } + [("Attic", "192.168.1.21", 8096)]
        XCTAssertEqual(taken(from: senders, on: []), ["Server 0", "Server 1", "Server 2", "Server 3", "Attic"])
    }

    // MARK: - Names

    func testANameIsShownOnOnePlainLine() {
        XCTAssertEqual(answer("one", " Living\n\n Room\u{202E}\t")?.name, "Living Room")
        XCTAssertEqual(answer("one", "\u{200B}\n")?.name, "Jellyfin")
        XCTAssertEqual(answer("one", String(repeating: "a", count: 500))?.name.count, 60)
        XCTAssertEqual(answer("one", "リビング 🍣")?.name, "リビング 🍣")
        // Letters and marks there is nothing to see of.
        XCTAssertEqual(answer("one", "\u{3164}\u{2800}\u{115F}\u{1160}\u{FFA0}")?.name, "Jellyfin")
        XCTAssertEqual(answer("one", "Attic\u{3164}\u{2800} 2")?.name, "Attic 2")
    }

    func testAccentsDontPileUpAndWhatIsWholeStaysWhole() {
        func scalars(_ name: String) -> [Unicode.Scalar]? { answer("one", name).map { Array($0.name.unicodeScalars) } }
        XCTAssertEqual(scalars("A" + String(repeating: "\u{301}\u{302}\u{303}", count: 20) + "ttic"), Array("A\u{301}\u{302}\u{303}ttic".unicodeScalars))
        XCTAssertEqual(scalars("Vie\u{323}\u{302}t"), Array("Vie\u{323}\u{302}t".unicodeScalars))
        XCTAssertEqual(scalars("\u{301}\u{301}Attic"), Array("Attic".unicodeScalars), "on nothing")
        for whole in ["👨‍👩‍👧‍👦", "👩🏽‍💻", "🏳️‍🌈", "❤️‍🔥", "🇨🇦", "3️⃣"] {
            XCTAssertEqual(scalars(whole), Array(whole.unicodeScalars))
            XCTAssertEqual(scalars(String(repeating: "x", count: 59) + whole + "y")?.suffix(whole.unicodeScalars.count), Array(whole.unicodeScalars)[...])
        }
        XCTAssertEqual(answer("one", "At\u{200D}tic")?.name, "At tic", "no hidden joiner in a word")
        // One "letter" to the system, however many people are in it.
        XCTAssertLessThanOrEqual(scalars("Us " + Array(repeating: "👩", count: 300).joined(separator: "\u{200D}"))?.count ?? 0, 120)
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

    /// Several saved with its name: the one its server ID says it is, wherever
    /// that stands, else the first.
    func testTheNoteIsAboutTheSavedServerItMostLikelyIs() throws {
        let note = "Same name as your saved server at "
        let attic = try saved("Home", "https://attic.example"), cabin = try saved("Home", "https://cabin.example")
        XCTAssertEqual(try notes(answer(), saved: [attic, cabin]), [note + "attic.example"])
        XCTAssertEqual(try notes(answer(), saved: [cabin, attic]), [note + "cabin.example"])
        XCTAssertEqual(
            try notes(answer(), saved: [saved("Home", "https://attic.example", id: "two"), saved("Home", "https://cabin.example", id: "one")]),
            [note + "cabin.example"])
        XCTAssertEqual(
            try notes(answer(), saved: [saved("Home", "https://attic.example"), saved("Home", "https://cabin.example", id: "one")]),
            [note + "cabin.example"])
        // A base path tells two at one address apart.
        XCTAssertEqual(
            try notes(answer(address: "http://x:8096/one"), saved: [saved("Home", "http://192.168.1.20:8096/two"), saved("Home", "http://192.168.1.20:8096/one")]),
            [])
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
        XCTAssertGreaterThan(server.url.port ?? 0, 0)

        // The address must be the responder's source IP, not the advertised
        // public hostname - that is what makes the URL usable on the LAN.
        let url = server.url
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
