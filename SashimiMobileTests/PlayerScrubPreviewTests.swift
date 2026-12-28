import SwiftUI
import XCTest
@testable import SashimiMobile

/// Chapters and scrubbing pictures in the iPhone, iPad and Mac player
/// (#1008). The controls are the real ones, read the way VoiceOver reads them.
@MainActor
final class PlayerScrubPreviewTests: XCTestCase {
    private var window: UIWindow?

    private static let describesViews: Bool = {
        guard let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let symbol = dlsym(library, "_AXSSetAutomationEnabled") else { return false }
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(1)
        return true
    }()

    override func setUp() async throws {
        XCTAssertTrue(Self.describesViews, "no way to read the player's controls")
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private static let chapters = #""Chapters":[{"StartPositionTicks":0,"Name":"Opening"},"#
        + #"{"StartPositionTicks":6000000000,"Name":"The Storm"},{"StartPositionTicks":18000000000,"Name":"Chapter 3"}]"#
    private static let pictures = #""Trickplay":{"m1":{"320":{"Width":320,"Height":180,"TileWidth":10,"TileHeight":10,"#
        + #""ThumbnailCount":360,"Interval":10000}}}"#

    func testTheChapterPlayingIsNamedUnderTheTimeline() async throws {
        try await show(fields: Self.chapters)
        await waitFor("the chapter") { self.value(of: "Chapters") == "Chapter 2 · The Storm" }
    }

    func testATitleWithOneChapterOffersNone() async throws {
        try await show(fields: #""Chapters":[{"StartPositionTicks":0,"Name":"Chapter 1"}]"#)
        await waitFor("the timeline") { self.value(of: "Playback position") != nil }
        XCTAssertNil(value(of: "Chapters"))
    }

    /// The finger at half an hour: that picture is asked for, and the chapter
    /// is the one under the finger, not the one playing.
    func testScrubbingAsksForThePictureUnderTheFinger() async throws {
        let client = try await show(fields: Self.chapters + "," + Self.pictures, dragTime: 1_800)
        await waitFor("the picture's request") { await !Self.pictureRequests(client).isEmpty }
        let requests = await Self.pictureRequests(client)
        // Picture 180 of 360, a hundred to a sheet.
        XCTAssertEqual(requests, ["trickplayTileRequest(m1 mediaSourceId:m1 width:320 sheet:1)"])
        XCTAssertEqual(value(of: "Chapters"), "Chapter 3")
    }

    /// A Plex title as `PlexTranslator` hands it over (#1213).
    func testAPlexTitleHasItsChaptersAndPictures() async throws {
        let plex = try JSONDecoder().decode(PlexMetadata.self, from: Data(#"""
        {"ratingKey":"1","type":"movie","title":"Lighthouse","duration":3600000,
         "Chapter":[{"tag":"Harbour","startTimeOffset":0},{"tag":"The Storm","startTimeOffset":600000},{"startTimeOffset":1800000}],
         "Media":[{"width":1280,"height":536,"Part":[{"id":7,"duration":3600000,"indexes":"sd"}]}]}
        """#.utf8))
        let client = FakeMediaServerClient(kind: .plex)
        let viewModel = PlayerViewModel(client: client)
        viewModel.currentMediaSource = PlexTranslator.mediaSources(plex).first
        try show(item: PlexTranslator.item(plex, libraryName: nil), viewModel: viewModel, dragTime: 1_795)
        await waitFor("the picture's request") { await !Self.pictureRequests(client).isEmpty }
        let requests = await Self.pictureRequests(client)
        XCTAssertEqual(requests, ["trickplayTileRequest(1 mediaSourceId:7 width:320 sheet:179)"])
        XCTAssertEqual(value(of: "Chapters"), "Chapter 2 · The Storm")
    }

    func testNothingIsAskedForUntilTheFingerIsDown() async throws {
        let client = try await show(fields: Self.pictures)
        await waitFor("the timeline") { self.value(of: "Playback position") != nil }
        let requests = await Self.pictureRequests(client)
        XCTAssertEqual(requests, [])
    }

    /// A download plays without the server, so it never asks it for pictures.
    func testADownloadAsksForNoPictures() async throws {
        let client = try await show(fields: Self.chapters + "," + Self.pictures, isOffline: true, dragTime: 1_800)
        await waitFor("the chapter under the finger") { self.value(of: "Chapters") == "Chapter 3" }
        let requests = await Self.pictureRequests(client)
        XCTAssertEqual(requests, [])
    }

    /// #1223: unless it brought its own along.
    func testADownloadShowsThePicturesItCameWith() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 180)).image { UIColor.red.setFill(); $0.fill($0.format.bounds) }
        try XCTUnwrap(picture.jpegData(compressionQuality: 0.8)).write(to: OfflinePictures.file(180, in: folder))

        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"m1","Name":"Lighthouse","Type":"Movie"}"#.utf8))
        let client = FakeMediaServerClient(kind: .jellyfin)
        let viewModel = PlayerViewModel(client: client)
        viewModel.offlinePictures = OfflinePictures(
            info: TrickplayInfo(width: 320, height: 180, tileWidth: 1, tileHeight: 1, thumbnailCount: 360, interval: 10_000),
            folder: folder)
        try show(item: item, viewModel: viewModel, isOffline: true, dragTime: 1_800)
        await waitFor("the buttons to go") { self.value(of: "Playback position") != nil && self.value(of: "Pause") == nil }
        let requests = await Self.pictureRequests(client)
        XCTAssertEqual(requests, [])
    }

    func testTheFingersPlaceIsATime() {
        XCTAssertEqual(PlayerScrubber.time(atX: 0, width: 400, duration: 3_600), 0)
        XCTAssertEqual(PlayerScrubber.time(atX: 100, width: 400, duration: 3_600), 900)
        XCTAssertEqual(PlayerScrubber.time(atX: 400, width: 400, duration: 3_600), 3_600)
        XCTAssertEqual(PlayerScrubber.time(atX: -30, width: 400, duration: 3_600), 0, "past the start")
        XCTAssertEqual(PlayerScrubber.time(atX: 900, width: 400, duration: 3_600), 3_600, "past the end")
        XCTAssertNil(PlayerScrubber.time(atX: 100, width: 400, duration: 0), "nothing loaded")
        XCTAssertNil(PlayerScrubber.time(atX: 100, width: 0, duration: 3_600))
    }

    /// The buttons a picture would cover step aside only when there is one.
    func testTheButtonsStepAsideForAPictureOnly() async throws {
        try await show(fields: Self.pictures, dragTime: 1_800)
        await waitFor("the buttons to go") { self.value(of: "Playback position") != nil && self.value(of: "Pause") == nil }
        try await show(fields: Self.chapters, dragTime: 1_800)
        await waitFor("the chapter") { self.value(of: "Chapters") == "Chapter 3" }
        XCTAssertNotNil(value(of: "Pause"))
    }

    /// On an iPhone held sideways the shading behind the title and the
    /// timeline stopped short of both sides, with a hard edge.
    func testTheShadingReachesTheSidesOfTheScreen() async throws {
        try await show(fields: Self.chapters, sideInsets: 59)
        await waitFor("the controls") { self.isShaded(x: 426, y: 4) && self.isShaded(x: 426, y: 389) }
        for x in [4, 848] {
            XCTAssertTrue(isShaded(x: x, y: 4), "the title's, at \(x)")
            XCTAssertTrue(isShaded(x: x, y: 389), "the timeline's, at \(x)")
            XCTAssertFalse(isShaded(x: x, y: 180), "the picture itself, at \(x)")
        }
        // What is on it stays clear of the notch.
        let close = try XCTUnwrap(frame(of: "Close Player"))
        XCTAssertEqual(close.minX, 59 + MobilePlayerOverlayLayout.phone.edgePadding, accuracy: 0.5)
    }

    // MARK: Helpers

    /// Whether the white behind the controls is darkened at a point.
    private func isShaded(x: Int, y: Int) -> Bool {
        guard let window else { return false }
        var pixel: [UInt8] = [255, 255, 255, 255]
        guard let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let point = image.cgImage?.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return false }
        context.draw(point, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel[0] < 200
    }

    private static func pictureRequests(_ client: FakeMediaServerClient) async -> [String] {
        await client.calls.filter { $0.hasPrefix("trickplayTileRequest") }
    }

    /// Ten minutes and a bit into an hour, on an iPhone held sideways.
    @discardableResult
    private func show(
        fields: String, isOffline: Bool = false, dragTime: Double? = nil, sideInsets: CGFloat = 0
    ) async throws -> FakeMediaServerClient {
        let item = try JSONDecoder().decode(
            BaseItemDto.self, from: Data(#"{"Id":"m1","Name":"Lighthouse","Type":"Movie",\#(fields)}"#.utf8)
        )
        let client = FakeMediaServerClient(kind: .jellyfin)
        try show(
            item: item, viewModel: PlayerViewModel(client: client), isOffline: isOffline, dragTime: dragTime, sideInsets: sideInsets
        )
        return client
    }

    private func show(
        item: BaseItemDto, viewModel: PlayerViewModel, isOffline: Bool = false, dragTime: Double? = nil, sideInsets: CGFloat = 0
    ) throws {
        let overlay = MobilePlayerOverlay(
            viewModel: viewModel, viewModes: VideoViewModeStore(), pictureInPicture: PictureInPictureModel(),
            item: item, isOffline: isOffline, showsEpisodeNavigation: false, layout: .phone,
            isVisible: .constant(true), playbackSpeed: .constant(1), onInteract: {}, onClose: {},
            fixedSnapshot: PlaybackSnapshot(current: 660, duration: 3600, isPlaying: true, rate: 1),
            fixedClock: Date(timeIntervalSince1970: 1_700_000_000), fixedDragTime: dragTime
        )
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window?.isHidden = true
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 852, height: 393)
        let controller = UIHostingController(rootView: ZStack { Color.white.ignoresSafeArea(); overlay })
        controller.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: sideInsets, bottom: 0, right: sideInsets)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        self.window = window
    }

    private func waitFor(_ what: String, _ condition: () async -> Bool) async {
        for _ in 0..<100 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("10 seconds passed before \(what)")
    }

    /// The value VoiceOver reads for the control called `label`; nil when
    /// there is no such control.
    private func value(of label: String) -> String? {
        control(label).map { $0.accessibilityValue ?? "" }
    }

    private func frame(of label: String) -> CGRect? { control(label)?.accessibilityFrame }

    private func control(_ label: String) -> NSObject? {
        var found: NSObject?
        func look(at object: NSObject) {
            if object.isAccessibilityElement, object.accessibilityLabel == label {
                found = object
                return
            }
            let elements = object.accessibilityElements ?? (0..<max(0, min(object.accessibilityElementCount(), 1000)))
                .compactMap { object.accessibilityElement(at: $0) }
            let views = (object as? UIView)?.subviews ?? []
            for child in elements.isEmpty ? views : elements { (child as? NSObject).map(look) }
        }
        window.map(look)
        return found
    }
}
