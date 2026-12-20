import XCTest
@testable import Sashimi

/// The client a screen calls, the offline probe and Siri's default server,
/// with Jellyfin and Plex servers saved side by side.
extension SessionManagerPlexTests {
    func testActiveServerAndNilUseTheCurrentClient() async throws {
        let (manager, jellyfin) = await jellyfinSession()
        XCTAssertTrue((manager.screenClient(forServerID: nil) as AnyObject) === JellyfinClient.shared)
        XCTAssertTrue((manager.screenClient(forServerID: jellyfin.id) as AnyObject) === JellyfinClient.shared)

        let plex = try await addPlex(manager)
        XCTAssertEqual(manager.screenClient(forServerID: nil).kind, .plex)
        XCTAssertEqual(manager.screenClient(forServerID: plex.id).kind, .plex)
    }

    /// Siri and Spotlight open Jellyfin titles while Plex is active: the page
    /// must call its own (scoped) server, never the Plex one.
    func testAJellyfinRouteWhilePlexIsActiveUsesTheScopedJellyfinClient() async throws {
        let (manager, jellyfin) = await jellyfinSession()
        _ = try await addPlex(manager)

        let opened = await manager.beginServerScope(for: jellyfin.id)
        let scope = try XCTUnwrap(opened)
        XCTAssertTrue((manager.screenClient(forServerID: jellyfin.id) as AnyObject) === manager.makeClient(for: jellyfin.id))
        let scoped = await JellyfinClient.shared.currentServerURL
        XCTAssertEqual(scoped, jellyfin.url)
        await manager.endServerScope(scope)
        XCTAssertEqual(manager.capabilities(forServerID: jellyfin.id), .jellyfin)
    }

    /// A saved server that is not the active one gets its own client even
    /// outside a scope: never the active server's (here Plex, or the shared
    /// Jellyfin client that follows the active Jellyfin server).
    func testANonActiveServerGetsItsOwnClientNotTheActiveOne() async throws {
        let (manager, jellyfin) = await jellyfinSession()
        let plex = try await addPlex(manager)
        XCTAssertEqual(manager.activeServerId, plex.id)

        let client = manager.screenClient(forServerID: jellyfin.id)
        XCTAssertEqual(client.kind, .jellyfin)
        XCTAssertFalse((client as AnyObject) === (manager.currentClient as AnyObject), "the active Plex client answered")
        XCTAssertTrue((client as AnyObject) === manager.makeClient(for: jellyfin.id))

        await manager.switchServer(to: jellyfin.id)
        let plexClient = manager.screenClient(forServerID: plex.id)
        XCTAssertEqual(plexClient.kind, .plex, "the active Jellyfin client answered for the Plex server")
    }

    func testProbeAsksTheActivePlexServer() async throws {
        let manager = makeManager()
        _ = try await addPlex(manager)
        JellyfinRouteStub.routes["GET /identity"] = (200, #"{"MediaContainer":{"machineIdentifier":"\#(machineID)"}}"#)
        let online = await manager.probeActiveServer()
        XCTAssertTrue(online)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/identity").count, 1, "the Plex server itself was asked")
    }

    /// Home again after a remote address: it still answers, so nothing fails,
    /// and a network change still moves playback back to the local one. At
    /// most once a minute.
    func testAnAnsweringRemoteAddressGivesWayToTheLocalOne() async throws {
        let manager = makeManager()
        let remote = PlexConnectionInfo(uri: url(remoteURI), isLocal: false, isRelay: false)
        let local = PlexConnectionInfo(uri: url(localURI), isLocal: true, isRelay: false)
        let (remoteURL, localURL) = (remote.uri, local.uri)
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { $0 == remoteURL }
        _ = try await manager.addPlexServers([choice(connections: [local, remote])], account: account)
        XCTAssertEqual(manager.serverURL, remoteURL)
        JellyfinRouteStub.routes["GET /identity"] = (200, #"{"MediaContainer":{"machineIdentifier":"\#(machineID)"}}"#)

        let counter = ProbeCounter()
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { _ in counter.bump(); return false }
        _ = await manager.probeActiveServer()
        await manager.plexLocalLookup?.value
        let firstLook = counter.count
        XCTAssertGreaterThan(firstLook, 0)
        XCTAssertEqual(manager.serverURL, remoteURL, "no local answer: stays where it works")
        _ = await manager.probeActiveServer()
        await manager.plexLocalLookup?.value
        XCTAssertEqual(counter.count, firstLook, "at most once a minute")

        let later = Date().addingTimeInterval(61)
        manager.plexNow = { later }
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { $0 == localURL }
        _ = await manager.probeActiveServer()
        await manager.plexLocalLookup?.value
        XCTAssertEqual(manager.serverURL, localURL)
    }

    /// A phone that left home Wi-Fi: the saved address is gone, another
    /// connection answers, and the server still counts as reachable there.
    func testProbeMovesToAnotherConnectionBeforeCallingThePlexServerGone() async throws {
        let manager = makeManager()
        let remote = PlexConnectionInfo(uri: url(remoteURI), isLocal: false, isRelay: false)
        let local = PlexConnectionInfo(uri: url(localURI), isLocal: true, isRelay: false)
        _ = try await manager.addPlexServers([choice(connections: [local, remote])], account: account)
        JellyfinRouteStub.transportFailures.insert("GET /identity")
        let remoteURL = remote.uri
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { $0 == remoteURL }

        let stillThere = await manager.probeActiveServer()
        XCTAssertTrue(stillThere)
        XCTAssertEqual(manager.serverURL, remoteURL)

        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(50)) { _ in false }
        let gone = await manager.probeActiveServer()
        XCTAssertFalse(gone)
    }

    func testSiriReadsAJellyfinServerWhileTheDefaultIsPlex() async throws {
        let plexOnly = makeManager()
        _ = try await addPlex(plexOnly)
        XCTAssertNil(plexOnly.defaultJellyfinServer)
        XCTAssertTrue(SavedServers.areOnlyPlex())

        let (mixed, jellyfin) = await jellyfinSession()
        let plex = try await addPlex(mixed)
        mixed.setDefaultServer(to: plex.id)
        XCTAssertEqual(mixed.defaultServer?.id, plex.id)
        XCTAssertEqual(mixed.defaultJellyfinServer?.id, jellyfin.id)
        XCTAssertFalse(SavedServers.areOnlyPlex())
    }
}

/// The season page asks the client it is given; its default follows the
/// active server (`TVSeamAuditTests` keeps a Jellyfin default from returning).
@MainActor
final class SeasonPageServerTests: XCTestCase {
    func testSeasonPageLoadsFromAPlexClient() async throws {
        func item(_ json: String) throws -> BaseItemDto { try JSONDecoder().decode(BaseItemDto.self, from: Data(json.utf8)) }
        let season = try item(#"{"Id":"20","Name":"Season 1","Type":"Season","SeriesId":"10"}"#)
        let episode = try item(#"{"Id":"30","Name":"Pilot","Type":"Episode","SeriesId":"10","SeasonId":"20"}"#)
        let show = try item(#"{"Id":"10","Name":"Show","Type":"Series"}"#)
        let plex = FakeMediaServerClient()
        await plex.configure { $0.items = ["20": season, "10": show]; $0.episodes = [episode] }

        let model = SeasonDetailViewModel(season: season, client: plex)
        await model.load()

        XCTAssertEqual(model.title, "Show")
        XCTAssertEqual(model.episodes.map(\.id), ["30"])
        XCTAssertFalse(model.loadFailed)
    }
}
