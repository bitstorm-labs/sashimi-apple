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

    // MARK: Helpers

    private static func pictureRequests(_ client: FakeMediaServerClient) async -> [String] {
        await client.calls.filter { $0.hasPrefix("trickplayTileRequest") }
    }

    /// Ten minutes and a bit into an hour, on an iPhone held sideways.
    @discardableResult
    private func show(
        fields: String, isOffline: Bool = false, dragTime: Double? = nil
    ) async throws -> FakeMediaServerClient {
        let item = try JSONDecoder().decode(
            BaseItemDto.self, from: Data(#"{"Id":"m1","Name":"Lighthouse","Type":"Movie",\#(fields)}"#.utf8)
        )
        let client = FakeMediaServerClient(kind: .jellyfin)
        let overlay = MobilePlayerOverlay(
            viewModel: PlayerViewModel(client: client), viewModes: VideoViewModeStore(), pictureInPicture: PictureInPictureModel(),
            item: item, isOffline: isOffline, showsEpisodeNavigation: false, layout: .phone,
            isVisible: .constant(true), playbackSpeed: .constant(1), onInteract: {}, onClose: {},
            fixedSnapshot: PlaybackSnapshot(current: 660, duration: 3600, isPlaying: true, rate: 1),
            fixedClock: Date(timeIntervalSince1970: 1_700_000_000), fixedDragTime: dragTime
        )
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 852, height: 393)
        window.rootViewController = UIHostingController(rootView: overlay)
        window.makeKeyAndVisible()
        self.window = window
        return client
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
        var found: String?
        func look(at object: NSObject) {
            if object.isAccessibilityElement, object.accessibilityLabel == label {
                found = object.accessibilityValue ?? ""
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
