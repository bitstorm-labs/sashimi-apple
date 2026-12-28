import SwiftData
import XCTest
@testable import SashimiMobile

/// Answers for `assets.stub`: artwork, a text subtitle and playback info.
private final class AssetStub: URLProtocol {
    nonisolated(unsafe) private static var asked: [String] = []
    /// Paths of requests that may use cellular.
    nonisolated(unsafe) private static var overCellular: [String] = []
    nonisolated(unsafe) private static var statuses: [String: Int] = [:]
    /// Seconds to hold the answer to playback info.
    @Locked static var playbackInfoDelay: TimeInterval = 0
    static let english = #"{"Type":"Subtitle","Index":2,"Codec":"subrip","Language":"eng","DisplayTitle":"English"}"#
    /// The title's streams in playback info, as JSON.
    @Locked static var streams = english
    private static let lock = NSLock()
    private var isStopped = false

    static func reset() {
        lock.withLock { asked = []; overCellular = []; statuses = [:]; unreachable = []; playbackInfoDelay = 0; streams = english }
    }
    /// Paths that end like one of these find no server. The client tries
    /// playback info again for several seconds.
    @Locked static var unreachable: [String] = []
    /// Paths ending in `suffix` answer `status` from now on.
    static func answer(_ suffix: String, with status: Int?) { lock.withLock { statuses[suffix] = status } }
    static var requests: [String] { lock.withLock { asked } }
    static var cellularRequests: [String] { lock.withLock { overCellular } }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "assets.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { Self.lock.withLock { isStopped = true } }

    override func startLoading() {
        guard let url = request.url else { return }
        let status = Self.lock.withLock {
            Self.asked.append(url.path)
            if request.allowsCellularAccess || request.allowsExpensiveNetworkAccess { Self.overCellular.append(url.path) }
            return Self.statuses.first { url.path.hasSuffix($0.key) }?.value ?? 200
        }
        if Self.unreachable.contains(where: { url.path.hasSuffix($0) }) {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let body = url.path.hasSuffix("/PlaybackInfo") ? "{\"MediaSources\":[{\"Id\":\"m1\",\"MediaStreams\":[\(Self.lock.withLock { Self.streams })]}]}" : "DATA"
        let answer = { [self] in
            guard !Self.lock.withLock({ isStopped }) else { return }
            if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil) {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        let delay = url.path.hasSuffix("/PlaybackInfo") ? Self.lock.withLock { Self.playbackInfoDelay } : 0
        if delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: answer)
        } else {
            answer()
        }
    }
}

/// With "Download over Cellular" off, a download's artwork and subtitles wait
/// for Wi-Fi like its video (they used to be fetched at once, on any network).
@MainActor
final class DownloadAssetsNetworkTests: XCTestCase {
    private let serverID = "assets-server"
    private var sandbox = FileManager.default.temporaryDirectory
    private var previousContainer: ModelContainer?
    private var previousCellular: Any?
    private var previousPath = (true, false, false)
    private var container: ModelContainer?
    private var manager: DownloadManager { .shared }

    override func setUp() async throws {
        try await super.setUp()
        AssetStub.reset()
        // Kept on disk: a run that crashed left them behind, and a settled
        // download fetches nothing.
        DownloadSubtitleCompletion.forget(recordID: key)
        DownloadArtworkCompletion.forget(recordID: key)
        DownloadSubtitlesOnServer.set(false, recordID: key)
        JellyfinClient.testURLProtocolClasses = [AssetStub.self]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AssetStub.self]
        DownloadAssetFetcher.sessionForTesting = URLSession(configuration: configuration)
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("assets-network-\(UUID().uuidString)", isDirectory: true)
        DownloadFileManager.rootOverrideForTests = sandbox
        previousContainer = manager.modelContainer
        let container = try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        self.container = container
        manager.setModelContainer(container)
        let url = try XCTUnwrap(URL(string: "http://assets.stub"))
        let server = ServerConfig(id: serverID, name: "Stub", url: url, username: "me", userId: "u1")
        manager.signInForTesting = { _ in (server, "token") }
        let monitor = NetworkMonitor.shared
        previousPath = (monitor.isConnected, monitor.isExpensive, monitor.isConstrained)
        previousCellular = UserDefaults.standard.object(forKey: DownloadNetworkPolicy.allowCellularKey)
        UserDefaults.standard.set(false, forKey: DownloadNetworkPolicy.allowCellularKey)
        // A test before this one may have ended on cellular: the change back
        // starts a pass of its own, and `backfillAssets` returns at once
        // while one runs. Let it come and go while there is nothing to fetch.
        try await settledOnWiFi()
    }

    override func tearDown() async throws {
        await manager.deleteDownload(itemId: "ep", serverID: serverID, userInitiated: false)
        NetworkMonitor.shared.pathDidChange(satisfied: previousPath.0, expensive: previousPath.1, constrained: previousPath.2)
        UserDefaults.standard.set(previousCellular, forKey: DownloadNetworkPolicy.allowCellularKey)
        manager.signInForTesting = nil
        if let previousContainer { manager.setModelContainer(previousContainer) }
        DownloadFileManager.rootOverrideForTests = nil
        DownloadAssetFetcher.sessionForTesting = nil
        JellyfinClient.testURLProtocolClasses = []
        try? FileManager.default.removeItem(at: sandbox)
        try await super.tearDown()
    }

    func testStartingADownloadOnCellularFetchesNoArtworkOrSubtitles() async throws {
        try await onCellular()
        try insert(.failed)

        await manager.retryDownload(itemId: "ep", serverID: serverID)
        try await Task.sleep(for: .seconds(1))

        XCTAssertEqual(AssetStub.requests, [], "everything waits for Wi-Fi, not only the video")
    }

    /// The video finished while the rest was waiting: the download is done,
    /// and Wi-Fi brings what is missing without being asked.
    func testAFinishedDownloadStaysFinishedAndGetsItsAssetsOnWiFi() async throws {
        try await onCellular()
        let item = try insert(.completed)
        await manager.backfillAssets()
        XCTAssertEqual(AssetStub.requests, [])
        XCTAssertEqual(item.status, .completed)

        onWiFi()
        try await wait("artwork and subtitles arrive") { self.onDisk == Self.everything }
        try await wait("the pass ends") { self.isSettled }
        XCTAssertEqual(item.status, .completed)

        let asked = AssetStub.requests.count
        await manager.backfillAssets()
        XCTAssertEqual(AssetStub.requests.count, asked, "nothing is asked for twice")
    }

    /// Only the artwork used to come before the video was done; one that then
    /// finished with no network had no subtitles.
    func testADownloadStillWaitingGetsItsSubtitlesOnWiFiToo() async throws {
        try await onCellular()
        let item = try insert(.queued)
        await manager.backfillAssets()
        XCTAssertEqual(AssetStub.requests, [])

        onWiFi()
        try await wait("artwork and subtitles arrive") { self.onDisk == Self.everything && self.isSettled }
        XCTAssertEqual(item.status, .queued, "the video is a matter of its own")
        XCTAssertEqual(AssetStub.cellularRequests, [], "playback info included")
    }

    /// The first fetch settles it: a later pass must not fetch it again.
    func testStartingADownloadOnWiFiSettlesItInOnePass() async throws {
        onWiFi()
        try insert(.failed)
        await manager.retryDownload(itemId: "ep", serverID: serverID)
        try await wait("everything arrives") { self.onDisk == Self.everything && self.isSettled }
        XCTAssertEqual(AssetStub.requests.filter { $0.hasSuffix("/PlaybackInfo") }.count, 1)
        XCTAssertEqual(AssetStub.requests.filter { $0.hasSuffix(".vtt") }.count, 1)
    }

    /// A refused sign-in or a gateway error passes; a 500 is the server's
    /// answer for a track it can't convert.
    func testOnlyAFinalAnswerSettlesASubtitle() async throws {
        onWiFi()
        try insert(.completed)
        for status in [401, 403, 408, 429, 502, 503, 504] {
            AssetStub.answer("/Stream.vtt", with: status)
            await manager.backfillAssets()
            XCTAssertFalse(isSettled, "HTTP \(status)")
        }
        AssetStub.answer("/Stream.vtt", with: 500)
        await manager.backfillAssets()
        XCTAssertTrue(isSettled)
    }

    /// A 404 for the title may be the server's or a reverse proxy's while the
    /// server restarts: enough to stop asking this launch, not to save.
    func testATitleAnswering404IsLeftAloneThisLaunchButNotSettled() async throws {
        onWiFi()
        try insert(.completed)
        DownloadSubtitlesOnServer.set(true, recordID: key)
        for path in ["/PlaybackInfo", "/Primary", "/Backdrop"] { AssetStub.answer(path, with: 404) }
        await manager.backfillAssets()
        await manager.backfillAssets()
        XCTAssertEqual(AssetStub.requests, ["/Items/ep/PlaybackInfo"], "asked once, and nothing else for that title")
        XCTAssertFalse(DownloadSubtitlesOnServer.recordIDs().contains(key), "nothing is waiting, after a relaunch either")
        XCTAssertFalse(DownloadArtworkCompletion.isComplete(recordID: key))
        XCTAssertFalse(DownloadSubtitleCompletion.isComplete(recordID: key))
    }

    /// "No such image" counts only from a server that just answered for the
    /// title itself.
    func testAMissingImageIsBelievedOnlyWhenTheTitleAnswers() async throws {
        onWiFi()
        try insert(.completed)
        AssetStub.answer("/Backdrop", with: 404)
        AssetStub.answer("/PlaybackInfo", with: 502)
        await manager.backfillAssets()
        XCTAssertFalse(DownloadArtworkCompletion.isComplete(recordID: key))

        AssetStub.answer("/PlaybackInfo", with: nil)
        await manager.backfillAssets()
        XCTAssertTrue(isSettled)
    }

    /// The player opened while a pass was fetching the title: it gets the
    /// tracks when that ends, instead of an empty menu.
    func testThePlayerWaitsForAFetchUnderWay() async throws {
        onWiFi()
        try insert(.completed)
        let pass = Task { await manager.backfillAssets() }
        await Task.yield()
        let subtitles = await manager.backfillSubtitles(itemId: "ep", serverID: serverID)
        await pass.value
        XCTAssertEqual(subtitles?.map(\.index), [2])
        XCTAssertEqual(AssetStub.requests.filter { $0.hasSuffix(".vtt") }.count, 1, "fetched once")
    }

    /// Deleted while the player waited: it must not be fetched all over again
    /// for a download that is gone.
    func testDeletingTheDownloadWhileThePlayerWaitsFetchesNothingMore() async throws {
        onWiFi()
        try insert(.completed)
        AssetStub.playbackInfoDelay = 1
        let pass = Task { await manager.backfillAssets() }
        await Task.yield()
        let player = Task { await manager.backfillSubtitles(itemId: "ep", serverID: serverID) }
        try await wait("the fetch is under way") { AssetStub.requests.contains { $0.hasSuffix("/PlaybackInfo") } }

        await manager.deleteDownload(itemId: "ep", serverID: serverID, userInitiated: false)
        let subtitles = await player.value
        await pass.value

        XCTAssertNil(subtitles)
        XCTAssertEqual(AssetStub.requests, ["/Items/ep/PlaybackInfo"])
        XCTAssertEqual(onDisk, [])
        XCTAssertFalse(DownloadArtworkCompletion.isComplete(recordID: key))
        XCTAssertFalse(DownloadSubtitleCompletion.isComplete(recordID: key))
    }

    /// #1141: the same while the player itself fetches them.
    func testDeletingTheDownloadStopsThePlayersOwnFetch() async throws {
        onWiFi()
        try insert(.completed)
        AssetStub.playbackInfoDelay = 1
        let player = Task { await manager.backfillSubtitles(itemId: "ep", serverID: serverID) }
        try await wait("the fetch is under way") { AssetStub.requests.contains { $0.hasSuffix("/PlaybackInfo") } }

        await manager.deleteDownload(itemId: "ep", serverID: serverID, userInitiated: false)
        let subtitles = await player.value

        XCTAssertNil(subtitles)
        XCTAssertEqual(onDisk, [])
        let folder = DownloadFileManager.itemDirectory(for: "ep", serverID: serverID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    /// Rows an earlier build stored twice show once in the player's menu.
    func testATrackStoredTwiceIsListedOnce() async throws {
        onWiFi()
        let item = try insert(.completed)
        await manager.backfillAssets()
        XCTAssertEqual(onDisk, Self.everything)
        // The fetched track's own row is written in the background. That used to
        // delete extra rows of the track (#1186): written after these, it took one
        // the main context still held, and deleting the download then crashed.
        manager.persistence.flush()
        let context = try XCTUnwrap(container).mainContext
        for _ in 0..<2 {
            item.subtitles.append(DownloadedSubtitle(language: "eng", displayTitle: "English", subtitleIndex: 2, fileName: "2_eng.vtt"))
        }
        try context.save()
        XCTAssertEqual(manager.offlineSubtitles(for: "ep", serverID: serverID).map(\.index), [2])
    }

    func testFailedAssetsLeaveTheDownloadFinishedAndAreTriedAgain() async throws {
        onWiFi()
        let item = try insert(.completed)
        for path in ["/Primary", "/Backdrop", "/PlaybackInfo"] { AssetStub.answer(path, with: 500) }
        await manager.backfillAssets()
        XCTAssertEqual(item.status, .completed)
        XCTAssertNil(item.errorMessage)
        XCTAssertEqual(onDisk, [])

        for path in ["/Primary", "/PlaybackInfo"] { AssetStub.answer(path, with: nil) }
        // This title has no backdrop, which is an answer too.
        AssetStub.answer("/Backdrop", with: 404)
        await manager.backfillAssets()
        XCTAssertEqual(onDisk, Self.everything.subtracting(["backdrop.jpg"]))
        XCTAssertTrue(isSettled)
    }

    /// #1235: the server had no poster in an earlier launch and has one now.
    func testAMissingPosterIsSavedOnceTheServerHasOne() async throws {
        try await settledOnWiFi()
        try insert(.completed)
        markSettled()

        AssetStub.answer("/Primary", with: 503)
        await manager.backfillAssets()
        XCTAssertEqual(onDisk, [])
        AssetStub.answer("/Primary", with: nil)
        await manager.backfillAssets()
        XCTAssertEqual(onDisk, ["poster.jpg", "series_poster.jpg"], "the posters, and nothing else that was settled")

        let asked = AssetStub.requests
        await manager.backfillAssets()
        XCTAssertEqual(AssetStub.requests, asked)
    }

    /// A title without a poster is asked about once a launch, not on every pass.
    func testAServerWithoutAPosterIsAskedOnceALaunch() async throws {
        try await settledOnWiFi()
        try insert(.completed)
        markSettled()
        AssetStub.answer("/Primary", with: 404)
        await manager.backfillAssets()
        let asked = AssetStub.requests
        XCTAssertEqual(asked.filter { $0.hasSuffix("/Primary") }.count, 2, "the still and the show's poster")
        await manager.backfillAssets()
        XCTAssertEqual(AssetStub.requests, asked)
    }

    /// A server that can't be reached isn't asked for every other download's
    /// pictures in the same pass; the next pass starts afresh.
    func testAServerOutOfReachIsAskedForPicturesOnceAPass() async throws {
        try await threePosterless()
        AssetStub.unreachable = ["/Primary"]
        await manager.backfillAssets()
        let titles = Set(AssetStub.requests.compactMap { path in ["ep", "ep2", "ep3"].first { path.contains("/\($0)/") } })
        XCTAssertEqual(titles.count, 1, "\(AssetStub.requests)")

        AssetStub.unreachable = []
        await manager.backfillAssets()
        for id in ["ep", "ep2", "ep3"] {
            XCTAssertTrue(DownloadFileManager.fileExists(at: DownloadFileManager.posterPath(for: id, serverID: serverID)), id)
        }
    }

    /// The same when it doesn't even answer for the first title.
    func testAServerThatDoesntAnswerForATitleIsNotAskedForPictures() async throws {
        try await threePosterless()
        AssetStub.unreachable = ["/PlaybackInfo"]
        await manager.backfillAssets()
        let asked = Set(AssetStub.requests)
        XCTAssertEqual(asked.count, 1, "\(asked)")
        XCTAssertTrue(asked.first?.hasSuffix("/PlaybackInfo") == true, "\(asked)")
    }

    private func threePosterless() async throws {
        try await settledOnWiFi()
        for id in ["ep", "ep2", "ep3"] {
            try insert(.completed, id: id)
            markSettled(id)
        }
        addTeardownBlock { @MainActor in
            for id in ["ep2", "ep3"] {
                await DownloadManager.shared.deleteDownload(itemId: id, serverID: "assets-server", userInitiated: false)
            }
        }
    }

    /// A missing poster keeps to the network rules too.
    func testAMissingPosterWaitsForWiFi() async throws {
        try await onCellular()
        try insert(.completed)
        markSettled()
        await manager.backfillAssets()
        XCTAssertEqual(AssetStub.requests, [])
        onWiFi()
        try await wait("the posters arrive") { self.onDisk == ["poster.jpg", "series_poster.jpg"] }
        XCTAssertEqual(AssetStub.cellularRequests, [])
    }

    func testWithCellularAllowedNothingWaits() async throws {
        UserDefaults.standard.set(true, forKey: DownloadNetworkPolicy.allowCellularKey)
        try await onCellular()
        try insert(.completed)
        await manager.backfillAssets()
        XCTAssertEqual(onDisk, Self.everything)
    }

    // MARK: - "Subtitles waiting for Wi-Fi" (#1095)

    /// Wi-Fi went before the subtitles were in: the row says so until they are.
    func testSubtitlesStillToComeAreReportedUntilTheyAreFetched() async throws {
        try await finishWithoutSubtitles()
        XCTAssertEqual(manager.subtitlesWaitingForWiFi, [], "nothing waits on Wi-Fi")

        try await onCellular()
        XCTAssertEqual(manager.subtitlesWaitingForWiFi, [key])
        NetworkMonitor.shared.pathDidChange(satisfied: false, expensive: false, constrained: false)
        try await wait("the downloads see no network") { self.manager.settledNetwork?.isConnected == false }
        XCTAssertEqual(manager.subtitlesWaitingForWiFi, [key], "no network at all: Wi-Fi is still what they need")

        AssetStub.answer("/Stream.vtt", with: nil)
        onWiFi()
        try await wait("they arrive") { self.isSettled }
        try await onCellular()
        XCTAssertEqual(manager.subtitlesWaitingForWiFi, [])
    }

    /// Queued from the title page, whose item lists its streams, with the
    /// server never asked: known all the same.
    func testSubtitlesTheTitlePageListedAreReported() async throws {
        try await onCellular()
        manager.enqueueDownload(item: try title(streams: AssetStub.english), quality: .high, serverID: serverID)
        XCTAssertEqual(AssetStub.requests, [])
        XCTAssertEqual(manager.subtitlesWaitingForWiFi, [key])

        await manager.deleteDownload(itemId: "ep", serverID: serverID, userInitiated: false)
        XCTAssertEqual(manager.subtitlesWaitingForWiFi, [])
    }

    /// No subtitles, or only picture ones, which can't be saved with a download.
    func testATitleWithNothingToFetchIsNotReported() async throws {
        let pictures = #"{"Type":"Subtitle","Index":2,"Codec":"PGSSUB","Language":"eng"}"#
        for streams in ["", pictures] {
            AssetStub.streams = streams
            // The artwork is still missing, so the download itself isn't settled.
            AssetStub.answer("/Primary", with: 503)
            try await settledOnWiFi()
            try insert(.completed)
            await manager.backfillAssets()
            try await onCellular()
            XCTAssertFalse(DownloadArtworkCompletion.isComplete(recordID: key))
            XCTAssertEqual(manager.subtitlesWaitingForWiFi, [], streams)
            await manager.deleteDownload(itemId: "ep", serverID: serverID, userInitiated: false)

            manager.enqueueDownload(item: try title(streams: streams), quality: .high, serverID: serverID)
            XCTAssertEqual(manager.subtitlesWaitingForWiFi, [], streams)
            await manager.deleteDownload(itemId: "ep", serverID: serverID, userInitiated: false)
        }
    }

    func testASettledFailureIsNotReported() async throws {
        try await settledOnWiFi()
        try insert(.completed)
        AssetStub.answer("/Stream.vtt", with: 500)
        await manager.backfillAssets()
        try await onCellular()
        XCTAssertEqual(manager.subtitlesWaitingForWiFi, [])
    }

    func testASignedOutServerIsNotReported() async throws {
        try await finishWithoutSubtitles()
        manager.signInForTesting = { _ in nil }
        try await onCellular()
        XCTAssertEqual(manager.subtitlesWaitingForWiFi, [])
    }

    func testNothingIsReportedWithCellularAllowed() async throws {
        try await finishWithoutSubtitles()
        UserDefaults.standard.set(true, forKey: DownloadNetworkPolicy.allowCellularKey)
        try await onCellular()
        XCTAssertEqual(manager.subtitlesWaitingForWiFi, [])
    }

    // MARK: - Helpers

    /// A finished download whose server knows its subtitles but could not
    /// hand them over yet.
    private func finishWithoutSubtitles() async throws {
        try await settledOnWiFi()
        try insert(.completed)
        AssetStub.answer("/Stream.vtt", with: 503)
        await manager.backfillAssets()
        XCTAssertFalse(DownloadSubtitleCompletion.isComplete(recordID: key))
    }

    /// As an earlier launch left it.
    private func markSettled(_ id: String = "ep") {
        let key = DownloadRecordKey.make(itemId: id, serverID: serverID)
        DownloadArtworkCompletion.markComplete(recordID: key)
        DownloadSubtitleCompletion.markComplete(recordID: key)
    }

    private func title(streams: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(
            "{\"Id\":\"ep\",\"Name\":\"Pilot\",\"Type\":\"Episode\",\"MediaStreams\":[\(streams)]}".utf8
        ))
    }

    private static let everything: Set<String> = ["poster.jpg", "backdrop.jpg", "series_poster.jpg", "2_eng.vtt"]

    /// The download's files, by name.
    private var onDisk: Set<String> {
        let folder = DownloadFileManager.itemDirectory(for: "ep", serverID: serverID)
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return Set(files.filter { !$0.hasDirectoryPath }.map(\.lastPathComponent))
    }

    private var key: String { DownloadRecordKey.make(itemId: "ep", serverID: serverID) }

    private var isSettled: Bool {
        DownloadArtworkCompletion.isComplete(recordID: key) && DownloadSubtitleCompletion.isComplete(recordID: key)
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out: \(what)")
    }

    private func onWiFi() {
        NetworkMonitor.shared.pathDidChange(satisfied: true, expensive: false, constrained: false)
    }

    /// `onWiFi`, once the downloads have acted on it: else going to cellular
    /// next may be no change to them. A pass the test before this one started
    /// may still be ending, with the network settled long ago: a test's own
    /// `backfillAssets` would return without having asked for anything.
    private func settledOnWiFi() async throws {
        let wifi = DownloadNetworkStatus(isConnected: true, isExpensive: false, isConstrained: false)
        let isNoChange = manager.settledNetwork == nil && DownloadNetworkStatus.current == wifi
        onWiFi()
        try await wait("the downloads see Wi-Fi, and no pass is under way") {
            (isNoChange || self.manager.settledNetwork == wifi) && !self.manager.isBackfillingAssets
        }
    }

    /// Returns once the downloads have acted on it. Switching back before that
    /// is no change at all to them.
    private func onCellular() async throws {
        NetworkMonitor.shared.pathDidChange(satisfied: true, expensive: true, constrained: false)
        let cellular = DownloadNetworkStatus(isConnected: true, isExpensive: true, isConstrained: false)
        try await wait("the downloads see cellular") { self.manager.settledNetwork == cellular }
    }

    @discardableResult
    private func insert(_ status: DownloadStatus, id: String = "ep") throws -> DownloadedItem {
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(itemId: id, name: "Pilot", itemType: .episode, quality: .high, serverID: serverID, seriesId: "show")
        item.status = status
        context.insert(item)
        try context.save()
        DownloadOwner.set("u1", recordID: item.recordID)
        return item
    }
}
