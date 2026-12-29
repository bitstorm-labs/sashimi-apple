import AppIntents
import Foundation
import XCTest
@testable import SashimiMobile

/// #412: the production `perform()` paths against stub servers, for each
/// case reachable without a device: no results, ambiguity, an offline
/// server, a deleted item, default versus explicit server, a missing sign-in,
/// and cancellation. Each test hands the intents a session snapshot through
/// `SashimiIntentSession.$override`; the servers answer through
/// `IntentAuditStub`.
@MainActor
@available(iOS 27.0, *)
final class SashimiIntentMatrixTests: XCTestCase {
    override func setUp() {
        super.setUp()
        IntentAuditStub.reset()
        JellyfinClient.testURLProtocolClasses = [IntentAuditStub.self]
    }

    override func tearDown() async throws {
        JellyfinClient.testURLProtocolClasses = []
        IntentAuditStub.reset()
        await MainActor.run { SashimiIntentCoordinator.shared.discardPendingRoute() }
        try await super.tearDown()
    }

    // MARK: fixtures

    private func server(_ name: String) -> ServerConfig {
        ServerConfig(id: name, name: name, url: URL(string: "http://\(name).intents.stub") ?? URL(fileURLWithPath: "/"),
                     username: "tester", userId: "u-\(name)")
    }

    private func session(
        _ servers: [ServerConfig],
        signedOut: Set<String> = [],
        active: String? = nil,
        default defaultID: String? = nil,
        isAuthenticated: Bool = true
    ) -> SashimiIntentSessionState {
        var tokens: [String: String] = [:]
        for server in servers where !signedOut.contains(server.id) {
            tokens[server.id] = "token-\(server.id)"
        }
        return SashimiIntentSessionState(
            isAuthenticated: isAuthenticated, isConnected: true, servers: servers, tokens: tokens,
            activeServerID: active, defaultServerID: defaultID ?? servers.first?.id
        )
    }

    private func items(_ entries: [String]) -> String {
        #"{"Items":[\#(entries.joined(separator: ","))],"TotalRecordCount":\#(entries.count)}"#
    }

    private func movie(_ id: String, _ name: String) -> String {
        #"{"Id":"\#(id)","Name":"\#(name)","Type":"Movie"}"#
    }

    private func series(_ id: String, _ name: String) -> String {
        #"{"Id":"\#(id)","Name":"\#(name)","Type":"Series"}"#
    }

    private func episode(_ id: String, series: String, seriesName: String) -> String {
        #"{"Id":"\#(id)","Name":"\#(id)","Type":"Episode","SeriesId":"\#(series)","SeriesName":"\#(seriesName)"}"#
    }

    private func searchRoute(_ server: ServerConfig) -> String {
        "\(server.url.host ?? "") /Users/\(server.userId)/Items"
    }

    private func play(_ term: String, in state: SashimiIntentSessionState) async throws {
        var intent = SashimiPlayVideoIntent()
        intent.term = term
        try await SashimiIntentSession.$override.withValue(state) {
            _ = try await intent.perform()
        }
    }

    private func expect(
        _ expected: SashimiSiriIntentError,
        _ body: () async throws -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch let error as SashimiSiriIntentError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("expected \(expected), got \(error)", file: file, line: line)
        }
    }

    private func playedEntity() async -> SashimiMediaEntity? {
        await MainActor.run {
            guard case .play(let request) = SashimiIntentCoordinator.shared.route else { return nil }
            return request.entity
        }
    }

    // MARK: no results

    func testNoMatchingTitleIsNotFound() async {
        let home = server("home")
        IntentAuditStub.routes[searchRoute(home)] = items([])
        await expect(.playbackNotFound) { try await self.play("Play Nothing Here", in: self.session([home])) }
        let played = await playedEntity()
        XCTAssertNil(played)
    }

    // MARK: offline servers

    /// The only server is down: Siri says it can't reach the server. Before
    /// #997 the failed search read as an empty answer: "not found".
    func testAnOfflineServerIsUnavailableNotNotFound() async {
        let home = server("home")
        IntentAuditStub.downHosts = [home.url.host ?? ""]
        await expect(.unavailableServer) { try await self.play("Play Dune", in: self.session([home])) }
    }

    /// The show was found, then the server stopped answering for Up Next.
    func testAServerThatStopsAnsweringMidRequestIsUnavailable() async {
        let home = server("home")
        IntentAuditStub.routes[searchRoute(home)] = items([series("show", "Ghosts")])
        IntentAuditStub.downHosts = ["\(home.url.host ?? "") /Shows/NextUp"]
        await expect(.unavailableServer) {
            try await self.play("Play the next episode of Ghosts", in: self.session([home]))
        }
    }

    /// One server down, the other has the title: it plays from there.
    func testOneOfflineServerDoesNotHideTheOthersTitle() async throws {
        let cabin = server("cabin"), home = server("home")
        IntentAuditStub.downHosts = [cabin.url.host ?? ""]
        IntentAuditStub.routes[searchRoute(home)] = items([movie("m-home", "Dune")])
        try await play("Play Dune", in: session([cabin, home]))
        let played = await playedEntity()
        XCTAssertEqual(played?.serverID, "home")
        XCTAssertEqual(played?.itemID, "m-home")
    }

    // MARK: ambiguity, default and explicit server

    /// The same title on two servers: the default server's copy plays, not
    /// the first saved server's.
    func testAmbiguousTitlePlaysTheDefaultServersCopy() async throws {
        let cabin = server("cabin"), home = server("home")
        IntentAuditStub.routes[searchRoute(cabin)] = items([movie("m-cabin", "Dune")])
        IntentAuditStub.routes[searchRoute(home)] = items([movie("m-home", "Dune")])
        try await play("Play Dune", in: session([cabin, home], default: "home"))
        let played = await playedEntity()
        XCTAssertEqual(played?.serverID, "home")
    }

    /// The server the app is showing wins over the default.
    func testTheActiveServerWinsOverTheDefault() async throws {
        let cabin = server("cabin"), home = server("home")
        IntentAuditStub.routes[searchRoute(cabin)] = items([movie("m-cabin", "Dune")])
        IntentAuditStub.routes[searchRoute(home)] = items([movie("m-home", "Dune")])
        try await play("Play Dune", in: session([cabin, home], active: "cabin", default: "home"))
        let played = await playedEntity()
        XCTAssertEqual(played?.serverID, "cabin")
    }

    /// A picked entity names its server: only that server is asked.
    func testAPickedTitleStaysOnItsOwnServer() async throws {
        let cabin = server("cabin"), home = server("home")
        let cabinHost = cabin.url.host ?? ""
        IntentAuditStub.routes["\(cabinHost) /Users/u-cabin/Items/ep1"] = episode("ep1", series: "show",
                                                                                 seriesName: "Ghosts")
        IntentAuditStub.routes["\(cabinHost) /Users/u-cabin/Items/show"] = series("show", "Ghosts")
        IntentAuditStub.routes["\(cabinHost) /Shows/NextUp"] = items([episode("ep2", series: "show",
                                                                                seriesName: "Ghosts")])
        let target = SashimiMediaEntity(id: SashimiMediaEntityIdentifier(serverID: "cabin", itemID: "ep1").rawValue,
                                        title: "ep1", serverID: "cabin", serverName: "cabin", itemID: "ep1",
                                        mediaType: "Episode", year: nil)
        let intent = SashimiEntityPlaybackIntent(target: target, mode: .upNext)

        try await SashimiIntentSession.$override.withValue(session([cabin, home], default: "home")) {
            _ = try await intent.perform()
        }

        let played = await playedEntity()
        XCTAssertEqual(played?.itemID, "ep2")
        XCTAssertEqual(played?.serverID, "cabin")
        XCTAssertFalse(IntentAuditStub.requests().contains { $0.hasPrefix(home.url.host ?? "-") })
    }

    // MARK: deleted items

    func testADeletedItemIsDroppedAndTheRestResolve() async throws {
        let home = server("home")
        let host = home.url.host ?? ""
        IntentAuditStub.routes["\(host) /Users/u-home/Items/kept"] = movie("kept", "Dune")
        // "gone" has no route: the server answers 404.
        let ids = ["gone", "kept"].map { SashimiMediaEntityIdentifier(serverID: "home", itemID: $0).rawValue }

        let found = try await SashimiIntentSession.$override.withValue(session([home])) {
            try await SashimiMediaEntityQuery().entities(for: ids)
        }

        XCTAssertEqual(found.map(\.itemID), ["kept"])
    }

    func testOpeningATitleFromARemovedServerIsUnavailable() async {
        let target = SashimiMediaEntity(id: "removed:m1", title: "Dune", serverID: "removed", serverName: "Old",
                                        itemID: "m1", mediaType: "Movie", year: nil)
        await expect(.unavailableServer) {
            try await SashimiIntentSession.$override.withValue(self.session([self.server("home")])) {
                _ = try await SashimiOpenMediaIntent(target: target).perform()
            }
        }
    }

    // MARK: sign-in

    func testSignedOutAsksForSignInBeforeAnyRequest() async {
        await expect(.authenticationRequired) {
            try await self.play("Play Dune", in: self.session([self.server("home")], isAuthenticated: false))
        }
        XCTAssertEqual(IntentAuditStub.requests(), [])
    }

    func testOpeningATitleOnAServerWithoutItsTokenAsksForSignIn() async {
        let home = server("home")
        let target = SashimiMediaEntity(id: "home:m1", title: "Dune", serverID: "home", serverName: "home",
                                        itemID: "m1", mediaType: "Movie", year: nil)
        await expect(.authenticationRequired) {
            try await SashimiIntentSession.$override.withValue(self.session([home], signedOut: ["home"])) {
                _ = try await SashimiOpenMediaIntent(target: target).perform()
            }
        }
    }

    /// Through the production resolver: the signed-out server's id is
    /// skipped, the healthy server's title still resolves.
    func testEntityLookupSkipsAServerMissingItsToken() async throws {
        let cabin = server("cabin"), home = server("home")
        IntentAuditStub.routes["home.intents.stub /Users/u-home/Items/m1"] = movie("m1", "Dune")
        let ids = [
            SashimiMediaEntityIdentifier(serverID: "cabin", itemID: "m9").rawValue,
            SashimiMediaEntityIdentifier(serverID: "home", itemID: "m1").rawValue
        ]
        let found = try await SashimiIntentSession.$override.withValue(session([cabin, home], signedOut: ["cabin"])) {
            try await SashimiMediaEntityQuery().entities(for: ids)
        }
        XCTAssertEqual(found.map(\.serverID), ["home"])
    }

    // MARK: cancellation

    func testACancelledRequestThrowsCancellationAndPlaysNothing() async throws {
        let home = server("home")
        IntentAuditStub.routes[searchRoute(home)] = items([movie("m1", "Dune")])
        let state = session([home])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await self.play("Play Dune", in: state)
        }
        do {
            try await task.value
            XCTFail("a cancelled request must not finish")
        } catch is CancellationError {
        } catch {
            XCTFail("expected cancellation, got \(error)")
        }
        let played = await playedEntity()
        XCTAssertNil(played)
    }

    // MARK: latest additions follow the default server

    func testLatestAdditionsComeFromTheDefaultServerOnly() async throws {
        let cabin = server("cabin"), home = server("home")
        IntentAuditStub.routes[searchRoute(home)] = items([movie("new", "Arrival")])
        IntentAuditStub.routes[searchRoute(cabin)] = items([movie("other", "Dune")])

        let entities = try await SashimiIntentSession.$override.withValue(session([cabin, home], default: "home")) {
            try await SashimiLatestAdditionsResolver.resolve().entities
        }

        XCTAssertEqual(entities.map(\.serverID), ["home"])
        XCTAssertFalse(IntentAuditStub.requests().contains { $0.hasPrefix("cabin.") })
    }

    // MARK: registration

    /// Each App Shortcut is one of the intents the provider registers, and the
    /// provider keeps one shortcut per action rather than one per title.
    /// (Every phrase naming \(.applicationName) is enforced at build time by
    /// the App Intents metadata processor.)
    func testTheShortcutsProviderRegistersEachAction() {
        XCTAssertEqual(SashimiAppShortcuts.appShortcuts.count, 6)
        XCTAssertEqual(SashimiPlaybackMode.allCases, [.automatic, .resume, .upNext, .newestEpisode])
        XCTAssertFalse(SashimiPlayVideoIntent.isDiscoverable, "the free-form String intent stays out of discovery")
    }
}
