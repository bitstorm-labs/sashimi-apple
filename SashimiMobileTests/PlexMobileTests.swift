import SwiftData
import SwiftUI
import XCTest
@testable import SashimiMobile

/// What iPhone, iPad and Mac offer on a Plex server, and that a Jellyfin
/// server's menus are exactly what they were.
@MainActor
final class PlexCapabilityGatingTests: XCTestCase {
    private let libraries = [JellyfinLibrary(id: "movies", name: "Movies", collectionType: "movies", imageTags: nil)]
    private let rows = [
        HomeRowConfig(type: .builtIn(.channels), isEnabled: true),
        HomeRowConfig(type: .library(id: "movies", name: "Movies"), isEnabled: true),
        HomeRowConfig(type: .list(id: "l1", title: "Family"), isEnabled: true)
    ]
    private let movies = SidebarSelection.library(id: "movies", name: "Movies", collectionType: "movies")

    private func item(_ type: String, seriesId: String? = nil) throws -> BaseItemDto {
        var json: [String: Any] = ["Id": "item", "Name": "Item", "Type": type]
        if let seriesId { json["SeriesId"] = seriesId }
        return try JSONDecoder().decode(BaseItemDto.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func rail(_ capabilities: ServerCapabilities, downloads: Bool) -> [SidebarSelection] {
        let available = RailOrder.mobileConditionalDestinations(
            seerr: .notConfigured, canViewDashboard: true, hasWatchlist: true, hasSavedDownloads: downloads, capabilities: capabilities
        )
        return SidebarSelection.railItems(rowConfigs: rows, libraries: libraries, available: available, capabilities: capabilities)
    }

    func testPlexSideMenuHidesWhatPlexHasNot() {
        XCTAssertEqual(rail(.plex, downloads: false), [.home, .search, movies, .downloads, .settings])
    }

    /// Switching to a server without downloads must not strand saved ones.
    func testDownloadsStayReachableWhileTheDeviceHoldsAny() {
        var without = ServerCapabilities.plex
        without.downloads = false
        XCTAssertTrue(rail(without, downloads: true).contains(.downloads))
        XCTAssertFalse(rail(without, downloads: false).contains(.downloads))
        XCTAssertTrue(RailOrder.showsDownloads(capabilities: .plex, hasSavedDownloads: false))
        XCTAssertTrue(RailOrder.showsDownloads(capabilities: .jellyfin, hasSavedDownloads: false))
    }

    func testJellyfinSideMenuIsUnchanged() {
        let before = SidebarSelection.railItems(
            rowConfigs: rows, libraries: libraries,
            available: RailOrder.conditionalDestinations(seerr: .notConfigured, canViewDashboard: true, hasWatchlist: true, hasDownloads: true)
        )
        XCTAssertEqual(rail(.jellyfin, downloads: false), before)
        XCTAssertTrue(before.contains(.lists) && before.contains(.finTV) && before.contains(.downloads))
    }

    func testHomeAndSideMenuSettingsListOnlyWhatTheServerHas() {
        let entries: [SideMenuOrder.Entry] = rows.map { .row($0.id) } + [.menuOnly(.lists), .menuOnly(.search)]
        XCTAssertEqual(entries.filter { $0.isListed(in: rows, capabilities: .plex) }, [.row("movies"), .menuOnly(.search)])
        XCTAssertEqual(entries.filter { $0.isListed(in: rows, capabilities: .jellyfin) }, entries)
    }

    func testLongPressMenuOnPlexOffersDownloads() throws {
        for (type, actions) in [("Movie", [ItemContextAction.play, .download]), ("Series", [.play])] {
            XCTAssertEqual(
                ItemContextAction.available(for: try item(type), isOnline: true, canManageChannels: false, hasDownload: false, capabilities: .plex),
                actions
            )
        }
        XCTAssertEqual(
            ItemContextAction.available(for: try item("Episode", seriesId: "s"), isOnline: true, canManageChannels: false,
                                        hasDownload: false, capabilities: .plex),
            [.play, .episodeDownloads]
        )
        XCTAssertEqual(
            ItemContextAction.available(for: try item("Episode", seriesId: "s"), isOnline: true, canManageChannels: false, hasDownload: false),
            [.play, .episodeDownloads]
        )
    }

    func testLibraryFiltersOnPlexHaveNoFavorites() {
        XCTAssertEqual(MobileLibraryFilter.available(for: .plex), [.all, .unwatched, .watched])
        XCTAssertEqual(MobileLibraryFilter.available(for: .jellyfin), MobileLibraryFilter.allCases)
    }

    // MARK: Sign-in

    private func server(_ kind: ServerKind) -> ServerConfig {
        var server = ServerConfig(id: "\(kind)", name: "Home", url: URL(fileURLWithPath: "/"), username: "me", userId: "u")
        server.kind = kind
        return server
    }

    func testEachServerKindGetsItsOwnSignIn() {
        XCTAssertEqual(MobileSignInStart.resolve(reauthServer: nil, sessionExpired: false), .choice(initialRoute: nil))
        XCTAssertEqual(MobileSignInStart.resolve(reauthServer: nil, sessionExpired: true), .choice(initialRoute: .jellyfin))
        let plex = server(.plex), jellyfin = server(.jellyfin)
        XCTAssertEqual(MobileSignInStart.resolve(reauthServer: plex, sessionExpired: true), .reauth(plex, .plex))
        XCTAssertEqual(MobileSignInStart.resolve(reauthServer: jellyfin, sessionExpired: true), .reauth(jellyfin, .jellyfin))
    }

    func testServerListNamesOwnerAndOfflineServers() {
        func choice(owned: Bool, owner: String?, online: Bool) -> PlexServerChoice {
            PlexServerChoice(id: "m", name: "Cabin", isOwned: owned, sourceTitle: owner, accessToken: "t", connections: [], presence: online)
        }
        XCTAssertEqual(MobilePlexPickerText.name(of: choice(owned: true, owner: nil, online: true)), "Cabin")
        XCTAssertEqual(MobilePlexPickerText.name(of: choice(owned: false, owner: "Alex", online: false)), "Cabin (offline)")
        XCTAssertEqual(MobilePlexPickerText.owner(of: choice(owned: true, owner: nil, online: true)), "Your server")
        XCTAssertEqual(MobilePlexPickerText.owner(of: choice(owned: false, owner: "Alex", online: true)), "Shared by Alex")
        XCTAssertEqual(MobilePlexPickerText.owner(of: choice(owned: false, owner: nil, online: true)), "Shared")
    }
}

/// Every request a Plex server's host receives, for the tests below.
private final class PlexHostStub: URLProtocol {
    @Locked static var routes: [String: String] = [:]
    @Locked static var requests: [URLRequest] = []
    /// Requests fail with no answer, as with the server gone.
    @Locked static var isUnreachable = false
    private static let lock = NSLock()

    static func reset() { lock.withLock { routes = [:]; requests = []; isUnreachable = false } }
    static func seen() -> [URLRequest] { lock.withLock { requests } }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url ?? URL(fileURLWithPath: "/")
        let (body, unreachable) = Self.lock.withLock { Self.requests.append(request); return (Self.routes[url.path], Self.isUnreachable) }
        if unreachable {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        if let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// The app signed in to a Plex server and nothing else.
@MainActor
final class PlexOnlyMobileSessionTests: XCTestCase {
    private var session: SessionManager { .shared }
    private var plexID = ""
    private var savedDefault: String?

    override func setUp() async throws {
        try await super.setUp()
        try XCTSkipUnless(session.servers.isEmpty, "needs a test host with no saved servers")
        PlexHostStub.reset()
        JellyfinClient.testURLProtocolClasses = [PlexHostStub.self]
        PlexHTTP.testURLProtocolClasses = [PlexHostStub.self]
        session.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { _ in true }
        let uri = try XCTUnwrap(URL(string: "https://plex.stub.test:32400"))
        let choice = PlexServerChoice(
            id: "machine", name: "Living Room", isOwned: true, sourceTitle: nil, accessToken: "server-token",
            connections: [PlexConnectionInfo(uri: uri, isLocal: true, isRelay: false)]
        )
        _ = try await session.addPlexServers([choice], account: PlexAccount(uuid: "account", username: "owner", thumb: nil))
        plexID = try XCTUnwrap(session.activeServerId)
        PlexHostStub.reset()
    }

    override func tearDown() async throws {
        if !plexID.isEmpty { await session.removeServer(id: plexID) }
        plexID = ""
        session.plexConnectionPicker = nil
        JellyfinClient.testURLProtocolClasses = []
        PlexHTTP.testURLProtocolClasses = []
        PlexHostStub.reset()
        try await super.tearDown()
    }

    private func item(_ type: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data("{\"Id\":\"7\",\"Name\":\"Item\",\"Type\":\"\(type)\"}".utf8))
    }

    /// Requests that only a Jellyfin client makes.
    private var jellyfinRequests: [String] {
        PlexHostStub.seen().filter { request in
            let path = request.url?.path ?? ""
            return request.value(forHTTPHeaderField: "X-Emby-Token") != nil
                || (request.value(forHTTPHeaderField: "Authorization") ?? "").contains("MediaBrowser")
                || ["/Users/", "/Items", "/System/"].contains { path.contains($0) }
        }.compactMap { $0.url?.path }
    }

    func testPlexIsTheActiveClient() {
        XCTAssertEqual(session.currentClient.kind, .plex)
        XCTAssertEqual(session.activeCapabilities, .plex)
    }

    func testTheAccentIsGoldWithDarkText() {
        XCTAssertEqual(MobileColors.accent, ServerAccent.plex)
        XCTAssertEqual(MobileColors.onAccent, ServerAccent.plexForeground)
        XCTAssertEqual(SidebarRailMetrics.selectedTint, ServerAccent.plex)
    }

    func testSiriAndSpotlightSendNothingToAPlexServer() async throws {
        let resolution = await SashimiMediaPlaybackResolver.resolve(request: SashimiPlaybackRequest(rawTerm: "Alias"))
        XCTAssertEqual(resolution.queriedServerCount, 0)
        let exact = await SashimiMediaPlaybackResolver.resolve(
            request: SashimiPlaybackRequest(rawTerm: "Alias"), serverID: plexID, itemID: "42"
        )
        XCTAssertEqual(exact.queriedServerCount, 0)
        let shortcutsServers = try await SashimiServerEntityQuery().suggestedEntities()
        XCTAssertTrue(shortcutsServers.isEmpty)
        XCTAssertEqual(jellyfinRequests, [])
    }

    func testSiriSaysPlexIsNotSupportedRatherThanUnreachable() {
        XCTAssertEqual(SashimiSiriIntentError.unavailableServer.errorDescription, SavedServers.plexNotSupportedHere)
        XCTAssertEqual(MultiServerTitleDiscoveryError.noAvailableServerSessions.errorDescription, SavedServers.plexNotSupportedHere)
    }

    /// A download asks the Plex server, never a Jellyfin one, and a server
    /// that doesn't say whether it is allowed gets no video request (#1221).
    func testADownloadAsksPlexAndNeedsAClearYes() async throws {
        PlexHostStub.routes["/library/metadata/42"] =
            #"{"MediaContainer":{"librarySectionID":1,"Metadata":[{"ratingKey":"42","type":"movie","title":"Movie"}]}}"#
        PlexHostStub.routes["/library/sections"] =
            #"{"MediaContainer":{"Directory":[{"key":"1","type":"movie","title":"Films"}]}}"#
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"42","Name":"Movie","Type":"Movie"}"#.utf8))
        let manager = DownloadManager.shared
        manager.enqueueDownload(item: item, quality: .high)
        for _ in 0..<400 where manager.downloadStatus(for: "42", serverID: plexID)?.status != .failed {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(
            manager.downloadStatus(for: "42", serverID: plexID)?.errorMessage, PlexDownloadRefusal.unclear.localizedDescription)
        XCTAssertNil(manager.localVideoURL(for: "42", serverID: plexID))
        XCTAssertEqual(jellyfinRequests, [])
        await manager.deleteDownload(itemId: "42", serverID: plexID, userInitiated: false)
        XCTAssertNil(manager.downloadStatus(for: "42", serverID: plexID))
    }

    /// #1235: the Downloads list asks for a missing picture on the download's
    /// own server, the way that kind of server gives it, whichever is active.
    func testADownloadsPictureComesFromItsOwnServer() async throws {
        PlexHostStub.routes["/base/Users/AuthenticateByName"] = #"{"User":{"Id":"u1","Name":"me"},"AccessToken":"tok","ServerId":"s"}"#
        PlexHostStub.routes["/base/Users/u1"] = #"{"Id":"u1","Name":"me"}"#
        try await session.login(
            serverURL: try XCTUnwrap(URL(string: "https://jellyfin.stub.test/base")), username: "me", password: "pw")
        let jellyfin = try XCTUnwrap(session.activeServer)
        addTeardownBlock { @MainActor in await SessionManager.shared.removeServer(id: jellyfin.id) }

        for active in [jellyfin.id, plexID] {
            await session.switchServer(to: active)
            XCTAssertEqual(session.activeServerId, active)
            let onPlex = DownloadArtwork.serverImageURL(itemId: "42", serverID: plexID, maxWidth: 180)
            XCTAssertEqual(
                onPlex?.absoluteString,
                "https://plex.stub.test:32400/photo/:/transcode?width=180&height=270&minSize=1&upscale=1&url=%2Flibrary%2Fmetadata%2F42%2Fthumb"
            )
            let onJellyfin = DownloadArtwork.serverImageURL(itemId: "0f3a", serverID: jellyfin.id, maxWidth: 180)
            XCTAssertEqual(onJellyfin?.absoluteString, "https://jellyfin.stub.test/base/Items/0f3a/Images/Primary?maxWidth=180")
            // The same id on both servers: each still gives its own title's picture.
            XCTAssertEqual(
                DownloadArtwork.serverImageURL(itemId: "42", serverID: jellyfin.id, maxWidth: 180)?.absoluteString,
                "https://jellyfin.stub.test/base/Items/42/Images/Primary?maxWidth=180"
            )
            // The offline show page looks up the logo the online page cached.
            for serverID in [plexID, jellyfin.id] {
                XCTAssertEqual(
                    DownloadArtwork.serverImageURL(
                        itemId: "7", serverID: serverID, imageType: "Logo", maxWidth: ImageSizing.mobileLogoWidth),
                    DetailContentModel(item: try item("Series"), serverID: serverID).logoURL(for: "7")
                )
            }
            XCTAssertNil(DownloadArtwork.serverImageURL(itemId: "42", serverID: "removed", maxWidth: 180), "no other server's")
        }
    }

    func testSearchOnPlexAsksThatServerAndSaysWhenItFails() async {
        PlexHostStub.routes["/hubs/search"] = #"""
        {"MediaContainer":{"size":1,"Hub":[{"type":"movie","size":1,
          "Metadata":[{"ratingKey":"7","type":"movie","title":"Arrival","year":2016}]}]}}
        """#
        let found = await MobileSearch.run(query: "arrival")
        XCTAssertEqual(found.results.map(\.item.name), ["Arrival"])
        XCTAssertEqual(found.results.map(\.serverID), [plexID])
        XCTAssertNil(found.warning)

        PlexHostStub.routes = [:]
        let failed = await MobileSearch.run(query: "arrival")
        XCTAssertTrue(failed.results.isEmpty)
        XCTAssertNotNil(failed.warning, "an error, not No Results")
        XCTAssertEqual(jellyfinRequests, [])
    }

    /// Opening a library asked for every page of it, one after another (#1020).
    func testOpeningALibraryAsksForItsFirstPageOnly() async throws {
        let titles = (0..<100).map { "{\"ratingKey\":\"\($0)\",\"type\":\"movie\",\"title\":\"Title \($0)\"}" }
        PlexHostStub.routes["/library/sections/1/all"] =
            "{\"MediaContainer\":{\"size\":100,\"totalSize\":250,\"Metadata\":[\(titles.joined(separator: ","))]}}"
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = UIHostingController(rootView: NavigationStack {
            MobileLibraryBrowseView(libraryId: "plex-section-1", libraryName: "Movies", collectionType: "movies")
        })
        window.isHidden = false
        defer { window.isHidden = true }

        func pagesAsked() -> Int { PlexHostStub.seen().filter { $0.url?.path == "/library/sections/1/all" }.count }
        for _ in 0..<100 where pagesAsked() == 0 { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(pagesAsked(), 1, "nothing was scrolled: the rest waits until it is needed")

        let grid = try XCTUnwrap(Self.verticalScrollView(in: window), "the library's grid")
        let bottom = grid.contentSize.height - grid.bounds.height
        grid.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
        for _ in 0..<100 where pagesAsked() == 1 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(pagesAsked(), 2, "the end of the grid asks for the next page")
        let start = PlexHostStub.seen().last { $0.url?.path == "/library/sections/1/all" }?
            .value(forHTTPHeaderField: "X-Plex-Container-Start")
        XCTAssertEqual(start, "100")
    }

    private static func verticalScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height + 1 { return scroll }
        for child in view.subviews {
            if let match = verticalScrollView(in: child) { return match }
        }
        return nil
    }

    /// Two servers saved: a title page asks the server its title is on, not
    /// the active one.
    func testATitlePageCallsTheServerItsTitleIsOn() async throws {
        let uri = try XCTUnwrap(URL(string: "https://cabin.stub.test:32400"))
        let cabin = PlexServerChoice(
            id: "cabin", name: "Cabin", isOwned: true, sourceTitle: nil, accessToken: "cabin-token",
            connections: [PlexConnectionInfo(uri: uri, isLocal: true, isRelay: false)]
        )
        _ = try await session.addPlexServers([cabin], account: PlexAccount(uuid: "account", username: "owner", thumb: nil))
        let cabinID = try XCTUnwrap(session.activeServerId)
        addTeardownBlock { @MainActor in await SessionManager.shared.removeServer(id: cabinID) }
        XCTAssertNotEqual(cabinID, plexID, "the server just added is the active one")
        let episode = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"42","Name":"Pilot","Type":"Episode"}"#.utf8))

        for (serverID, host) in [(plexID, "plex.stub.test"), (cabinID, "cabin.stub.test"), (nil, "cabin.stub.test")] as [(String?, String)] {
            PlexHostStub.requests = []
            _ = await DetailContentModel(item: episode, serverID: serverID).loadedSeries(id: "7")
            let asked = PlexHostStub.seen().filter { $0.url?.path == "/library/metadata/7" }
            XCTAssertEqual(Set(asked.compactMap { $0.url?.host }), [host])
        }
    }

    func testSettingsShowsThePlexAccountRowForASignedInAccount() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "plex-row-\(UUID().uuidString)"))
        let account = PlexAccount(uuid: "account", username: "owner", thumb: nil)
        defaults.set(try JSONEncoder().encode(account), forKey: PlexAccountStore.accountKey)
        let model = PlexSettingsModel(account: PlexAccountStore(defaults: defaults, keychain: MemoryToken("token")))

        XCTAssertEqual(model.row, .account(username: "owner", watchlist: .hidden))
        XCTAssertEqual(model.actions, [.signOut])
        XCTAssertFalse(PlexAccountText.signOutOnlyHere.contains("Apple TV"))
        XCTAssertTrue(PlexAccountStore.sharedSignIn === PlexAccountStore.shared)
    }

    private final class MemoryToken: PlexTokenStore {
        private var token: String?
        init(_ token: String?) { self.token = token }
        func get() -> String? { token }
        func set(_ token: String?) -> Bool { self.token = token; return true }
    }

    func testSpotlightIndexesNoPlexServer() {
        XCTAssertEqual(session.servers.map(\.kind), [.plex])
        if #available(iOS 18.0, *) {
            XCTAssertTrue(SashimiMediaSpotlightIndexer.indexed(session.servers).isEmpty)
        }
    }

    // MARK: Keep Next (#1070)

    /// The app's own wiring: the service watches the saved servers.
    private func keepNextOnTwoServers() -> KeepNextEpisodesStore {
        let store = KeepNextEpisodesStore.shared
        store.set(count: 3, serverID: plexID, seriesId: "show")
        store.set(count: 1, serverID: "another-server", seriesId: "show")
        let ids = [plexID, "another-server"]
        addTeardownBlock { @MainActor in ids.forEach { store.removeAll(serverID: $0) } }
        return store
    }

    func testRemovingAServerTakesItsKeepNextSettingsWithIt() async {
        let store = keepNextOnTwoServers()

        await session.removeServer(id: plexID)

        XCTAssertEqual(store.count(serverID: plexID, seriesId: "show"), 0)
        XCTAssertEqual(store.count(serverID: "another-server", seriesId: "show"), 1)
    }

    func testSigningOutTakesTheServersKeepNextSettingsWithIt() async {
        let store = keepNextOnTwoServers()

        session.logout()
        await session.pendingTeardown?.value

        XCTAssertEqual(store.count(serverID: plexID, seriesId: "show"), 0)
        XCTAssertEqual(store.count(serverID: "another-server", seriesId: "show"), 1)
    }

    /// An expired session keeps the server for signing in again, and what
    /// was set up on it.
    func testAnExpiredSessionKeepsTheKeepNextSettings() async {
        let store = keepNextOnTwoServers()

        session.logout(reason: .sessionExpired)
        await session.pendingTeardown?.value

        XCTAssertEqual(store.count(serverID: plexID, seriesId: "show"), 3)
    }

    /// Downloads' "Go to show" for a Jellyfin show while Plex is active opens
    /// in that server's scope; the active server's own titles need none.
    func testADownloadedShowOpensOnItsOwnServer() {
        let jellyfin = ServerConfig(id: "jf", name: "Home", url: URL(fileURLWithPath: "/"), username: "me", userId: "u")
        let plex = ServerConfig(id: "px", name: "Plex", url: URL(fileURLWithPath: "/"), username: "me", userId: "u")
        let manager = SessionManager(restoreOnLaunch: false, initialServers: [jellyfin, plex],
                                     initialActiveServerId: "px", initialDefaultServerId: "px")
        XCTAssertEqual(DownloadedTitlePage.scopedServer(for: "jf", isOnline: true, session: manager)?.id, "jf")
        XCTAssertNil(DownloadedTitlePage.scopedServer(for: "px", isOnline: true, session: manager))
        XCTAssertNil(DownloadedTitlePage.scopedServer(for: "jf", isOnline: false, session: manager), "offline: the device's own list")
        XCTAssertNil(DownloadedTitlePage.scopedServer(for: nil, isOnline: true, session: manager))
    }

    /// The Plex server going away mid-session asks for a probe, so the app can
    /// turn to its offline screens.
    func testALostPlexServerAsksForAnOfflineProbe() async throws {
        try await assertALostServerAsksForAProbe()
    }

    /// Starting over (a server switch) starts the failure window over too: a
    /// failure there within 10 s of the last one still probes. The nightly
    /// run repeats each test and failed on the repeat.
    func testAServerSwitchStartsTheFailureWindowOver() async throws {
        try await assertALostServerAsksForAProbe()
        PlexHostStub.isUnreachable = false
        try await assertALostServerAsksForAProbe()
    }

    private func assertALostServerAsksForAProbe(file: StaticString = #filePath, line: UInt = #line) async throws {
        let probes = Probes()
        NetworkMonitor.shared.startServerProbing { await probes.add(); return true }
        for _ in 0..<100 where await probes.count == 0 { try await Task.sleep(for: .milliseconds(20)) }
        let before = await probes.count
        try await Task.sleep(for: .milliseconds(100))

        PlexHostStub.isUnreachable = true
        _ = try? await session.currentClient.getItem(itemId: "1")

        for _ in 0..<100 where await probes.count == before { try await Task.sleep(for: .milliseconds(20)) }
        let after = await probes.count
        XCTAssertGreaterThan(after, before, file: file, line: line)
    }

    private actor Probes {
        private(set) var count = 0
        func add() { count += 1 }
    }

    /// Signing in again to a server that is no longer shared closes that sheet
    /// and asks Remove / Not now, in the same turn.
    func testTheNoLongerSharedQuestionFollowsTheSignInSheet() async throws {
        let server = try XCTUnwrap(session.servers.first)
        let window = try promptWindow()
        let root = try XCTUnwrap(window.rootViewController)

        session.reauthServer = server
        // At rest: UIKit refuses a question asked over a moving sheet.
        try await wait("the sign-in sheet") { Self.isAtRest(root) && root.presentedViewController != nil }

        session.reportPlexServerNoLongerShared(server)
        try await wait("the question") { root.presentedViewController is UIAlertController }
        try await endPrompts(in: window)
    }

    /// A session that expires while a sign-in sheet is up takes the sheet's
    /// presenter with it, and SwiftUI never reports that sheet dismissed. In
    /// the app's own window: the question must still be asked afterwards. One
    /// "sheet is up" flag on the session stayed set and held it back for good;
    /// with two windows it is also a likely cause of the test above being
    /// flaky (#1075).
    func testTheQuestionIsAskedAfterTheSessionExpiredUnderTheSignInSheet() async throws {
        let server = try XCTUnwrap(session.servers.first)
        let app = try appRoot()
        session.reauthServer = server
        try await wait("the sign-in sheet") {
            Self.isAtRest(app) && app.presentedViewController != nil && !(app.presentedViewController is UIAlertController)
        }

        session.logout(reason: .sessionExpired)
        await session.pendingTeardown?.value
        try await wait("the sheet to go with the signed-in app") { app.presentedViewController == nil }

        session.reportPlexServerNoLongerShared(server)
        try await wait("the question") { app.presentedViewController is UIAlertController }
        try await endPrompts()
    }

    private func wait(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, for condition: () -> Bool
    ) async throws {
        let came = try await comes(condition)
        XCTAssertTrue(came, "never came: \(what)", file: file, line: line)
    }

    private func comes(within seconds: Int = 10, _ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<(seconds * 50) where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }

    /// Nothing over `root` is arriving or leaving.
    private static func isAtRest(_ root: UIViewController) -> Bool {
        guard let shown = root.presentedViewController else { return true }
        return !shown.isBeingPresented && !shown.isBeingDismissed && shown.transitionCoordinator == nil
    }

    private var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    /// The app's own window, which follows the same session.
    private func appRoot() throws -> UIViewController {
        try XCTUnwrap(scene?.windows.first { $0.rootViewController != nil }?.rootViewController)
    }

    private func promptWindow() throws -> UIWindow {
        let window = UIWindow(windowScene: try XCTUnwrap(scene))
        window.rootViewController = UIHostingController(
            rootView: Text("app").reauthPrompts { _ in Text("sign in") }.environmentObject(session)
        )
        window.makeKeyAndVisible()
        return window
    }

    /// Takes the prompts back and returns once they have left every window
    /// (the app's own asks too), so none is in the way of the next test.
    /// SwiftUI leaves a question on screen when it is taken back while still
    /// arriving: then it is asked again, and taken back at rest.
    private func endPrompts(in window: UIWindow? = nil, file: StaticString = #filePath, line: UInt = #line) async throws {
        let server = try XCTUnwrap(session.servers.first)
        let roots = [try appRoot(), window?.rootViewController].compactMap { $0 }
        var gone = false
        for _ in 0..<5 where !gone {
            session.reportPlexServerNoLongerShared(server)
            _ = try await comes(within: 3) { roots.allSatisfy { Self.isAtRest($0) && $0.presentedViewController != nil } }
            session.dismissPlexServerUnavailable()
            gone = try await comes(within: 3) { roots.allSatisfy { $0.presentedViewController == nil } }
        }
        XCTAssertTrue(gone, "a prompt is still on screen", file: file, line: line)
        window?.isHidden = true
    }

    /// The cause of #987: the alert was asked for while the sheet was still
    /// animating away, and UIKit refused it, so it never showed. It now
    /// waits until the sheet reports its dismissal finished.
    func testTheNoLongerSharedAlertWaitsForTheSheetToGo() throws {
        let server = try XCTUnwrap(session.servers.first)
        XCTAssertFalse(PlexServerUnavailableAlert.isShown(unavailable: server, reauthSheetIsUp: true))
        XCTAssertTrue(PlexServerUnavailableAlert.isShown(unavailable: server, reauthSheetIsUp: false))
        XCTAssertFalse(PlexServerUnavailableAlert.isShown(unavailable: nil, reauthSheetIsUp: false))
    }
}

/// `JellyfinClient.shared` in the mobile app is for Jellyfin-only features;
/// everything else follows the active server. Each entry says what keeps it
/// off a Plex server.
final class MobileSeamAuditTests: XCTestCase {
    /// "file:member" → what keeps it off a Plex server.
    private static let allowed: [String: String] = [
        "AppIntents/SashimiIntentMediaDestinationView.swift:getItem": "inside a Jellyfin server scope",
        "Views/Home/MobileChannelsRow.swift:syncImageURL": "SashimiTV (capabilities.channels)",
        "Views/Home/MobileGuideView.swift:getItem": "SashimiTV (capabilities.channels)",
        "Views/Home/MobileReminderBanner.swift:getItem": "SashimiTV (capabilities.channels)",
        "Views/Lists/MobileListDetailView.swift:getRandomItem": "capabilities.lists",
        "Views/Lists/MobileWatchlistView.swift:syncImageURL": "capabilities.watchlist",
        "Views/Lists/MobileWatchlistTitleView.swift:syncImageURL": "capabilities.watchlist",
        "Views/Lists/MobileWatchlistTitleView.swift:getItem": "capabilities.watchlist",
        "Views/Detail/DetailContentModel.swift:refreshMetadata": "capabilities.refreshMetadata",
        "Views/Detail/DetailContentModel.swift:deleteItem": "capabilities.deleteItem",
        "Downloads/Services/DownloadAssetFetcher.swift:urlSession": "only its session: the requests are DownloadSource's"
    ]

    func testOnlyJellyfinFeaturesNameTheSharedJellyfinClient() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("SashimiMobile")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        let direct = try NSRegularExpression(pattern: #"JellyfinClient\.shared(?:\.(\w+))?|Client\??\s*=\s*\.shared\b"#)
        var found: Set<String> = []
        for case let file as URL in files where file.pathExtension == "swift" {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//"),
                      let match = direct.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) else { continue }
                let member = Range(match.range(at: 1), in: code).map { String(code[$0]) } ?? "default"
                found.insert("\(file.path.dropFirst(root.path.count + 1)):\(member)")
            }
        }
        XCTAssertFalse(found.isEmpty, "the source tree was not found")
        XCTAssertEqual(found.subtracting(Self.allowed.keys).sorted(), [], "use the active server's client, or add the gate here")
        XCTAssertEqual(Set(Self.allowed.keys).subtracting(found).sorted(), [], "stale entries")
    }
}
