import XCTest
@testable import Sashimi

/// Switching back to a Plex server rebuilds Home (the root is keyed on the
/// session), and the new Home used to sit on "Loading your library…" until
/// every request had answered (~15 s on a real TV over the public address).
/// It now shows that server's last rows at once and refreshes behind them
/// (#942). Jellyfin is unchanged.
@MainActor
final class PlexHomeSnapshotTests: XCTestCase {
    private let suite = "PlexHomeSnapshotTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private func client(kind: ServerKind, server: String) throws -> FakeMediaServerClient {
        FakeMediaServerClient(kind: kind, serverURL: URL(string: "https://\(server).example"), userId: "user-\(UUID().uuidString)")
    }

    /// Loads Home once on `first`, then builds a fresh Home (as a switch back
    /// does) on `second`, the same server and user, whose requests fail.
    private func reopen(kind: ServerKind) async throws -> HomeViewModel {
        let first = try client(kind: kind, server: "server-a")
        let resume = try decode(BaseItemDto.self, #"{"Id":"m1","Name":"Movie","Type":"Movie","UserData":{"PlaybackPositionTicks":100}}"#)
        let library = try decode(JellyfinLibrary.self, #"{"Id":"1","Name":"Movies","CollectionType":"movies"}"#)
        await first.configure {
            $0.libraryViews = [library]
            $0.resumeItems = [resume]
        }
        let loaded = HomeViewModel(client: first, hideStore: ContinueWatchingHideStore(defaults: defaults))
        await loaded.loadContent()
        XCTAssertEqual(loaded.continueWatchingItems.map(\.id), ["m1"])

        let serverURL = await first.serverURL, userId = await first.userId
        let second = FakeMediaServerClient(kind: kind, serverURL: serverURL, userId: userId)
        await second.configure { $0.error = FakeMediaServerClient.Failure() }
        let reopened = HomeViewModel(client: second, hideStore: ContinueWatchingHideStore(defaults: defaults))
        await reopened.loadContent()
        return reopened
    }

    func testPlexHomeShowsTheLastRowsWhileItReloads() async throws {
        let home = try await reopen(kind: .plex)
        XCTAssertEqual(home.continueWatchingItems.map(\.id), ["m1"], "the server's last rows, not a blank Home")
        XCTAssertEqual(home.libraries.map(\.id), ["1"])
    }

    func testJellyfinHomeIsUnchanged() async throws {
        let home = try await reopen(kind: .jellyfin)
        XCTAssertEqual(home.continueWatchingItems.map(\.id), [])
        XCTAssertEqual(home.libraries.map(\.id), [])
    }

    /// Another server's rows are never shown.
    func testAnotherPlexServerStartsEmpty() async throws {
        _ = try await reopen(kind: .plex)
        let other = try client(kind: .plex, server: "server-b")
        await other.configure { $0.error = FakeMediaServerClient.Failure() }
        let home = HomeViewModel(client: other, hideStore: ContinueWatchingHideStore(defaults: defaults))
        await home.loadContent()
        XCTAssertEqual(home.continueWatchingItems.map(\.id), [])
    }

    /// A card removed from Continue Watching stays gone on a switch back,
    /// instead of returning until the reload replaces the row (review I4).
    func testARemovedCardDoesNotReturnOnASwitchBack() async throws {
        let first = try client(kind: .plex, server: "server-c")
        let kept = try decode(BaseItemDto.self, #"{"Id":"m2","Name":"Kept","Type":"Movie","UserData":{"PlaybackPositionTicks":100}}"#)
        let removed = try decode(BaseItemDto.self, #"{"Id":"m1","Name":"Gone","Type":"Movie","UserData":{"PlaybackPositionTicks":100}}"#)
        await first.configure { $0.resumeItems = [removed, kept] }
        let home = HomeViewModel(client: first, hideStore: ContinueWatchingHideStore(defaults: defaults))
        await home.loadContent()
        await first.configure { $0.resumeItems = [kept] } // the server after the removal
        await home.removeFromContinueWatching(removed)
        XCTAssertEqual(home.continueWatchingItems.map(\.id), ["m2"])

        let serverURL = await first.serverURL, userId = await first.userId
        let second = FakeMediaServerClient(kind: .plex, serverURL: serverURL, userId: userId)
        await second.configure { $0.error = FakeMediaServerClient.Failure() }
        let reopened = HomeViewModel(client: second, hideStore: ContinueWatchingHideStore(defaults: defaults))
        await reopened.loadContent()
        XCTAssertEqual(reopened.continueWatchingItems.map(\.id), ["m2"], "the removed card stays gone")
    }

    func testForgettingAServerDropsItsSnapshot() {
        let snapshot = HomeSnapshots.Snapshot(
            continueWatchingItems: [], continueWatchingLibraryNames: [:], libraries: [],
            heroItems: [], heroItemLibraryNames: [:], heroItemLibraryIds: [:]
        )
        let store = HomeSnapshots()
        store.store(snapshot, for: "plex:server-1|account")
        store.store(snapshot, for: "plex:server-10|account")
        store.forget(serverID: "server-1")
        XCTAssertNil(store.snapshot(for: "plex:server-1|account"))
        XCTAssertNotNil(store.snapshot(for: "plex:server-10|account"), "only that server's")
    }

    /// Item 8's root cause: Home's loads ran one stage after another. The
    /// hero row's per-library fetches now run while Continue Watching is
    /// still loading, so a cold launch isn't the sum of every round trip.
    func testHeroFetchesRunWhileContinueWatchingLoads() async throws {
        let fake = try client(kind: .plex, server: "server-d")
        let library = try decode(JellyfinLibrary.self, #"{"Id":"1","Name":"Movies","CollectionType":"movies"}"#)
        let resume = try decode(BaseItemDto.self, #"{"Id":"m1","Name":"Movie","Type":"Movie","UserData":{"PlaybackPositionTicks":100}}"#)
        await fake.configure {
            $0.libraryViews = [library]
            $0.resumeItems = [resume]
            $0.holdResumeUntilLatest = true
        }
        let home = HomeViewModel(client: fake, hideStore: ContinueWatchingHideStore(defaults: defaults))
        await home.loadContent()
        let timedOut = await fake.holdTimedOut
        XCTAssertFalse(timedOut, "the latest-media fetch started while Continue Watching was in flight")
        XCTAssertEqual(home.continueWatchingItems.map(\.id), ["m1"])
        XCTAssertEqual(home.libraries.map(\.id), ["1"])
    }

    /// Review R2: one slow library's latest items must not hold back the
    /// library rows (each row loads its own items); the hero still waits for
    /// every library and keeps their order. Jellyfin and Plex alike.
    func testASlowLibraryDoesNotHoldBackTheRows() async throws {
        for kind in [ServerKind.jellyfin, .plex] {
            let fake = try client(kind: kind, server: "server-slow-\(kind)")
            let fast = try decode(JellyfinLibrary.self, #"{"Id":"1","Name":"Movies","CollectionType":"movies"}"#)
            let slow = try decode(JellyfinLibrary.self, #"{"Id":"2","Name":"Shows","CollectionType":"tvshows"}"#)
            let movie = try decode(BaseItemDto.self, #"{"Id":"m9","Name":"Movie","Type":"Movie"}"#)
            let show = try decode(BaseItemDto.self, #"{"Id":"s9","Name":"Show","Type":"Series"}"#)
            await fake.configure {
                $0.libraryViews = [fast, slow]
                $0.latestByLibrary = ["1": [movie], "2": [show]]
                $0.holdLatestFor = ["2"]
            }
            let home = HomeViewModel(client: fake, hideStore: ContinueWatchingHideStore(defaults: defaults))
            let load = Task { await home.loadContent() }

            let started = Date()
            while home.libraries.isEmpty, Date().timeIntervalSince(started) < 30 {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(home.libraries.map(\.id), ["1", "2"], "\(kind): rows are up while one library is slow")
            XCTAssertTrue(home.heroItems.isEmpty, "\(kind): the hero waits for every library")

            await fake.configure { $0.holdLatestFor = [] }
            await load.value
            XCTAssertEqual(Set(home.heroItems.map(\.id)), ["m9", "s9"], "\(kind): the hero has both libraries")
            XCTAssertEqual(home.heroItemLibraryIds, ["m9": "1", "s9": "2"])
        }
    }

    /// Review R3: a Home load that began before its server was removed, and
    /// finishes after, must not put that server's rows back.
    func testALateSaveForAForgottenServerIsDropped() {
        let snapshot = HomeSnapshots.Snapshot(
            continueWatchingItems: [], continueWatchingLibraryNames: [:], libraries: [],
            heroItems: [], heroItemLibraryNames: [:], heroItemLibraryIds: [:]
        )
        let store = HomeSnapshots()
        store.store(snapshot, for: "plex:server-1|account")
        store.forget(serverID: "server-1")
        store.store(snapshot, for: "plex:server-1|account") // the load in flight finishes
        XCTAssertNil(store.snapshot(for: "plex:server-1|account"))

        store.remember(serverID: "server-1") // added back and activated
        store.store(snapshot, for: "plex:server-1|account")
        XCTAssertNotNil(store.snapshot(for: "plex:server-1|account"))
    }
}
