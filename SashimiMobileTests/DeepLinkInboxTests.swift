import XCTest
@testable import SashimiMobile

/// The `sashimi://` flow in `ContentView`: a link that can't open yet is
/// stashed, replayed once signed in, and the last link wins.
final class DeepLinkInboxTests: XCTestCase {
    private func link(_ action: String, _ id: String) throws -> DeepLink {
        try XCTUnwrap(DeepLink(url: try XCTUnwrap(URL(string: "sashimi://\(action)/\(id)"))))
    }

    private let idA = "f4c8e9d2a1b34c5d9e0f1a2b3c4d5e6f"
    private let idB = "0123456789abcdef0123456789abcdef"

    func testASignedInLinkResolvesAtOnceAndIsNotKept() throws {
        var inbox = DeepLinkInbox()
        let play = try link("play", idA)
        XCTAssertEqual(inbox.receive(play, isAuthenticated: true, closeStoryForNavigation: { false }), .resolve(play))
        XCTAssertNil(inbox.pending)
        XCTAssertNil(inbox.replay(isAuthenticated: true))
    }

    func testALinkBeforeSignInWaitsAndReplaysOnce() throws {
        var inbox = DeepLinkInbox()
        let item = try link("item", idA)
        XCTAssertEqual(inbox.receive(item, isAuthenticated: false, closeStoryForNavigation: { false }), .stashed)
        XCTAssertNil(inbox.replay(isAuthenticated: false), "still signed out")
        XCTAssertEqual(inbox.replay(isAuthenticated: true), item)
        XCTAssertNil(inbox.replay(isAuthenticated: true), "replayed once")
    }

    func testTheLastStashedLinkWins() throws {
        var inbox = DeepLinkInbox()
        _ = inbox.receive(try link("play", idA), isAuthenticated: false, closeStoryForNavigation: { false })
        let second = try link("item", idB)
        _ = inbox.receive(second, isAuthenticated: false, closeStoryForNavigation: { false })
        XCTAssertEqual(inbox.replay(isAuthenticated: true), second)
    }

    /// An open Wrapped story is closed first; the link presents after it has
    /// gone, so it is kept rather than resolved under the story.
    func testALinkThatClosedTheWrappedStoryWaitsForItsDismissal() throws {
        var inbox = DeepLinkInbox()
        let play = try link("play", idA)
        XCTAssertEqual(inbox.receive(play, isAuthenticated: true, closeStoryForNavigation: { true }), .stashed)
        XCTAssertEqual(inbox.replay(isAuthenticated: true), play)
    }

    func testTheStoryIsOnlyClosedForASignedInUser() throws {
        var inbox = DeepLinkInbox()
        var closed = false
        _ = inbox.receive(try link("play", idA), isAuthenticated: false, closeStoryForNavigation: { closed = true; return true })
        XCTAssertFalse(closed)
    }

    /// A link waiting for the story to go, then a newer one that resolves at
    /// once: the older must not replay afterwards and replace it.
    func testALinkThatResolvesNowSupersedesAnOlderStash() throws {
        var inbox = DeepLinkInbox()
        _ = inbox.receive(try link("play", idA), isAuthenticated: true, closeStoryForNavigation: { true })
        let newer = try link("item", idB)
        XCTAssertEqual(inbox.receive(newer, isAuthenticated: true, closeStoryForNavigation: { false }), .resolve(newer))
        XCTAssertNil(inbox.replay(isAuthenticated: true))
    }

    func testSigningOutDiscardsAWaitingLink() throws {
        var inbox = DeepLinkInbox()
        _ = inbox.receive(try link("play", idA), isAuthenticated: false, closeStoryForNavigation: { false })
        inbox.discard()
        XCTAssertNil(inbox.replay(isAuthenticated: true))
    }
}
