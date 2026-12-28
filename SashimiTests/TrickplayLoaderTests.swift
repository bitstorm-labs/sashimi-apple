import Combine
import CoreGraphics
import UIKit
import XCTest
@testable import Sashimi

/// The scrub preview's sheet loader: what it asks for while the head moves
/// between sheets, and what a slow, late or failed answer does to the tile.
@MainActor
final class TrickplayLoaderTests: XCTestCase {
    private static let info = TrickplayInfo(
        width: 320, height: 180, tileWidth: 10, tileHeight: 10, thumbnailCount: 950, interval: 10_000
    )
    /// Sheet 0 holds 0–999 s, sheet 1 1 000–1 999 s.
    private static let onSheet0 = 0.0, onSheet1 = 1_234.0

    /// Answers each sheet fetch in call order: held ones wait for `release`.
    @MainActor
    private final class SheetServer {
        var fetches = 0
        var held: Set<Int> = []
        var answers: [Int: CGImage?] = [:]
        var waiting: [Int: CheckedContinuation<CGImage?, Never>] = [:]
        let image: CGImage

        init(image: CGImage) { self.image = image }

        func fetch() async -> CGImage? {
            fetches += 1
            let call = fetches
            if held.contains(call) {
                return await withCheckedContinuation { waiting[call] = $0 }
            }
            return answers[call] ?? image
        }

        /// Until fetch number `call` is waiting on `release`.
        func arrived(_ call: Int) async {
            while waiting[call] == nil { await Task.yield() }
        }

        func release(_ call: Int, with image: CGImage?) async {
            await arrived(call)
            waiting.removeValue(forKey: call)?.resume(returning: image)
        }
    }

    private var fake: FakeMediaServerClient!
    private var server: SheetServer!
    private var loader: TrickplayLoader!

    override func setUp() async throws {
        fake = FakeMediaServerClient(kind: .jellyfin)
        await fake.configure { $0.trickplayRequest = URLRequest(url: URL(fileURLWithPath: "/sheet.jpg")) }
        server = SheetServer(image: try XCTUnwrap(Self.image()))
        let server = server!
        loader = TrickplayLoader(client: fake) { _ in await server.fetch() }
        loader.configure(itemId: "item1", mediaSourceId: "abc", info: Self.info)
    }

    /// A download's pictures come from its folder, never from the server.
    func testAFolderIsReadInsteadOfTheServer() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let sheet = UIImage(cgImage: try XCTUnwrap(Self.image()))
        try XCTUnwrap(sheet.pngData()).write(to: OfflinePictures.file(1, in: folder))
        loader.configure(itemId: "item1", mediaSourceId: "abc", info: Self.info, folder: folder)
        loader.show(headSeconds: Self.onSheet1)
        await loader.loadTask?.value
        XCTAssertNotNil(loader.tile)
        // Not in the folder: nothing to show, and still nobody is asked.
        loader.show(headSeconds: Self.onSheet0)
        await loader.loadTask?.value
        XCTAssertNil(loader.tile)
        XCTAssertEqual(server.fetches, 0)
    }

    /// The head moved on to sheet 1 while sheet 0 was loading: sheet 0's
    /// late answer never replaces sheet 1's thumbnail.
    func testLateAnswerForTheOldSheetKeepsTheNewTile() async throws {
        server.held = [1]
        loader.show(headSeconds: Self.onSheet0)
        let oldLoad = loader.loadTask
        await server.arrived(1)
        loader.show(headSeconds: Self.onSheet1)
        await loader.loadTask?.value
        let newTile = try XCTUnwrap(loader.tile)

        await server.release(1, with: try XCTUnwrap(Self.image()))
        await oldLoad?.value

        XCTAssertTrue(loader.tile === newTile)
    }

    /// Back on the held sheet, the load for the sheet just left stops, and
    /// its answer neither replaces the held sheet nor the tile.
    func testReturningToTheHeldSheetStopsTheOtherLoad() async throws {
        loader.show(headSeconds: Self.onSheet0)
        await loader.loadTask?.value
        server.held = [2]
        loader.show(headSeconds: Self.onSheet1)
        let sheet1Load = loader.loadTask
        await server.arrived(2)
        XCTAssertNil(loader.tile, "sheet 0 has no picture for there")
        loader.show(headSeconds: Self.onSheet0 + 10)
        let tile = try XCTUnwrap(loader.tile)

        await server.release(2, with: try XCTUnwrap(Self.image()))
        await sheet1Load?.value
        XCTAssertTrue(loader.tile === tile)

        loader.show(headSeconds: Self.onSheet0 + 20)
        await loader.loadTask?.value
        XCTAssertEqual(server.fetches, 2, "sheet 0 is still held: no new fetch")
    }

    /// A head that stays on one thumbnail (the 0.5 s tick) changes nothing.
    func testStillHeadPublishesNothing() async throws {
        loader.show(headSeconds: Self.onSheet0)
        await loader.loadTask?.value
        var changes = 0
        let watch = loader.objectWillChange.sink { changes += 1 }
        defer { watch.cancel() }

        loader.show(headSeconds: Self.onSheet0 + 5)   // still thumbnail 0
        loader.show(headSeconds: Self.onSheet0)

        XCTAssertEqual(changes, 0)
        XCTAssertEqual(server.fetches, 1)
    }

    /// A failed sheet isn't asked for again during that scrub, but the next
    /// scrub tries again.
    func testFailedSheetIsRetriedOnTheNextScrub() async {
        server.answers[1] = .some(nil)
        loader.show(headSeconds: Self.onSheet0)
        await loader.loadTask?.value
        loader.show(headSeconds: Self.onSheet0 + 10)
        await loader.loadTask?.value
        XCTAssertEqual(server.fetches, 1)
        XCTAssertNil(loader.tile)

        loader.endScrub()
        loader.show(headSeconds: Self.onSheet0)
        await loader.loadTask?.value
        XCTAssertEqual(server.fetches, 2)
        XCTAssertNotNil(loader.tile)
    }

    // MARK: - One picture per request (Plex, #1213)

    /// A picture every ten seconds, each asked for on its own.
    private func scrubOneByOne() {
        loader.configure(itemId: "item1", mediaSourceId: "7", info: TrickplayInfo(
            width: 320, height: 134, tileWidth: 1, tileHeight: 1, thumbnailCount: 720, interval: 10_000
        ))
    }

    private func sheetsAskedFor() async -> [String] {
        await fake.calls.compactMap { $0.components(separatedBy: "sheet:").last.map { String($0.dropLast()) } }
    }

    /// Waits for the load in flight and the ones it starts in turn.
    private func settle() async {
        var last: Task<Void, Never>?
        while let task = loader.loadTask, task != last {
            await task.value
            last = task
        }
    }

    /// The head runs on while the first picture loads. That one still shows,
    /// and the next request is for where the head is by then, not for every
    /// place it passed.
    func testAMovingHeadAsksOnlyForWhereItIs() async throws {
        scrubOneByOne()
        server.held = [1, 2]
        loader.show(headSeconds: 0)
        await server.arrived(1)
        for seconds in [10.0, 20, 30, 40] { loader.show(headSeconds: seconds) }
        let first = try XCTUnwrap(Self.image()), second = try XCTUnwrap(Self.image())
        await server.release(1, with: first)
        await server.arrived(2)
        XCTAssertTrue(loader.tile === first, "something to look at meanwhile")
        await server.release(2, with: second)
        await settle()
        XCTAssertTrue(loader.tile === second)
        let asked = await sheetsAskedFor()
        XCTAssertEqual(asked, ["0", "4"])
    }

    /// The last picture stays up until the next one is in; grey in between
    /// would flicker all the way along the bar.
    func testTheLastPictureStaysUntilTheNextIsIn() async throws {
        scrubOneByOne()
        loader.show(headSeconds: 0)
        await settle()
        let shown = try XCTUnwrap(loader.tile)
        server.held = [2]
        loader.show(headSeconds: 10)
        await server.arrived(2)
        XCTAssertTrue(loader.tile === shown)
        await server.release(2, with: nil)
        await settle()
        XCTAssertNil(loader.tile, "no picture of another moment for one that failed")
    }

    func testANewScrubDoesNotStartWithTheLastOnesPicture() async throws {
        scrubOneByOne()
        loader.show(headSeconds: 0)
        await settle()
        loader.endScrub()
        server.held = [2]
        loader.show(headSeconds: 3_000)
        XCTAssertNil(loader.tile)
        await server.release(2, with: nil)
        await settle()
    }

    /// Whatever its size: Plex's picture needn't be exactly as tall as worked
    /// out from the video.
    func testAPictureOfItsOwnIsShownWhole() async throws {
        scrubOneByOne()
        loader.show(headSeconds: 0)
        await settle()
        XCTAssertEqual(loader.tile?.width, 3_200)
    }

    private static func image() -> CGImage? {
        CGContext(
            data: nil, width: 3_200, height: 1_800, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )?.makeImage()
    }
}
