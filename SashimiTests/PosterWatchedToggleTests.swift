import XCTest
@testable import Sashimi

/// Mark Watched/Unwatched from a poster's context menu (#994). The card,
/// Home's rows and the library grid all follow `PlayedStateChange`, so the
/// mark must announce itself once the server has accepted it.
@MainActor
final class PosterWatchedToggleTests: XCTestCase {
    func testAnAcceptedMarkIsAnnounced() async {
        let client = FakeMediaServerClient()
        let announced = expectation(forNotification: .sashimiPlayedStateDidChange, object: nil) { note in
            PlayedStateChange.from(note) == PlayedStateChange(itemId: "m1", played: true)
        }

        let accepted = await MediaPosterButton.setPlayed(true, itemId: "m1", client: client)

        XCTAssertTrue(accepted)
        await fulfillment(of: [announced], timeout: 1)
        let calls = await client.calls
        XCTAssertEqual(calls, ["markPlayed(m1)"])
    }

    func testARefusedMarkIsNotAnnounced() async {
        let client = FakeMediaServerClient()
        await client.configure { $0.error = FakeMediaServerClient.Failure() }
        let announced = expectation(forNotification: .sashimiPlayedStateDidChange, object: nil)
        announced.isInverted = true

        let accepted = await MediaPosterButton.setPlayed(false, itemId: "m1", client: client)

        XCTAssertFalse(accepted)
        await fulfillment(of: [announced], timeout: 0.3)
    }

    /// The card keeps the item its row gave it, unwatched, until the row is
    /// refetched: the mark shows meanwhile, and not on the next item a reused
    /// card is given.
    func testTheCardShowsItsOwnMarkUntilTheRowIsRefetched() throws {
        func item(_ id: String) throws -> BaseItemDto {
            try JSONDecoder().decode(BaseItemDto.self, from: Data("{\"Id\":\"\(id)\",\"Name\":\"\(id)\",\"Type\":\"Movie\"}".utf8))
        }
        let mark = PlayedStateChange(itemId: "m1", played: true)

        XCTAssertFalse(MediaPosterButton.showsPlayed(item: try item("m1"), localMark: nil))
        XCTAssertTrue(MediaPosterButton.showsPlayed(item: try item("m1"), localMark: mark))
        XCTAssertFalse(MediaPosterButton.showsPlayed(item: try item("m2"), localMark: mark))
    }
}
