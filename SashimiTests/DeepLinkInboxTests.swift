import XCTest
@testable import Sashimi

/// The tvOS `ContentView` shares `DeepLinkInbox` with iOS: a link that
/// resolves at once supersedes an older stashed one, so a stale link never
/// replays over a newer one that already opened.
final class DeepLinkInboxTVTests: XCTestCase {
    private func link(_ action: String, _ id: String) throws -> DeepLink {
        try XCTUnwrap(DeepLink(url: try XCTUnwrap(URL(string: "sashimi://\(action)/\(id)"))))
    }

    private let idA = "f4c8e9d2a1b34c5d9e0f1a2b3c4d5e6f"
    private let idB = "0123456789abcdef0123456789abcdef"

    func testALinkThatResolvesNowSupersedesAnOlderStash() throws {
        var inbox = DeepLinkInbox()
        // Top Shelf link while Wrapped is open: the story closes, the link waits.
        _ = inbox.receive(try link("play", idA), isAuthenticated: true, closeStoryForNavigation: { true })
        // A newer link, after the story is gone, opens immediately.
        let newer = try link("item", idB)
        XCTAssertEqual(inbox.receive(newer, isAuthenticated: true, closeStoryForNavigation: { false }), .resolve(newer))
        // The story's onDismiss replay must find nothing stale.
        XCTAssertNil(inbox.replay(isAuthenticated: true))
    }

    func testALinkBeforeSessionRestoreReplaysOnceSignedIn() throws {
        var inbox = DeepLinkInbox()
        let item = try link("item", idA)
        XCTAssertEqual(inbox.receive(item, isAuthenticated: false, closeStoryForNavigation: { false }), .stashed)
        XCTAssertEqual(inbox.replay(isAuthenticated: true), item)
        XCTAssertNil(inbox.replay(isAuthenticated: true))
    }

    func testSigningOutDiscardsAWaitingLink() throws {
        var inbox = DeepLinkInbox()
        _ = inbox.receive(try link("play", idA), isAuthenticated: false, closeStoryForNavigation: { false })
        inbox.discard()
        XCTAssertNil(inbox.replay(isAuthenticated: true))
    }
}
