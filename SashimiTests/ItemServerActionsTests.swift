import XCTest
@testable import Sashimi

/// More › Refresh Metadata and Delete on a title page (parity with Roku's
/// DetailActions): Refresh for administrators, Delete when the server says
/// the item's `CanDelete`. Both used to show for everyone and end in a 403.
@MainActor
final class ItemServerActionsTests: XCTestCase {
    private func item(canDelete: Bool?) throws -> BaseItemDto {
        let flag = canDelete.map { ",\"CanDelete\":\($0)" } ?? ""
        return try JSONDecoder().decode(BaseItemDto.self, from: Data("{\"Id\":\"m1\",\"Name\":\"Heat\",\"Type\":\"Movie\"\(flag)}".utf8))
    }

    func testRefreshMetadataIsForAdministratorsOnly() throws {
        let movie = try item(canDelete: nil)
        XCTAssertTrue(ItemServerActions.resolve(for: movie, capabilities: .jellyfin, isAdministrator: true, onActiveServer: true).refreshMetadata)
        XCTAssertFalse(ItemServerActions.resolve(for: movie, capabilities: .jellyfin, isAdministrator: false, onActiveServer: true).refreshMetadata)
        XCTAssertFalse(ItemServerActions.resolve(for: movie, capabilities: .plex, isAdministrator: true, onActiveServer: true).refreshMetadata)
    }

    func testDeleteFollowsTheItemsCanDelete() throws {
        XCTAssertTrue(ItemServerActions.resolve(for: try item(canDelete: true), capabilities: .jellyfin,
                                                isAdministrator: false, onActiveServer: true).delete,
                      "a user with content deletion rights who is not an administrator")
        XCTAssertFalse(ItemServerActions.resolve(for: try item(canDelete: false), capabilities: .jellyfin,
                                                 isAdministrator: true, onActiveServer: true).delete,
                       "being an administrator is not enough on its own")
        XCTAssertFalse(ItemServerActions.resolve(for: try item(canDelete: nil), capabilities: .jellyfin,
                                                 isAdministrator: true, onActiveServer: true).delete,
                       "unknown until the server says so")
        XCTAssertFalse(ItemServerActions.resolve(for: try item(canDelete: true), capabilities: .plex,
                                                 isAdministrator: true, onActiveServer: true).delete)
    }

    func testEditingIsForAdministratorsOnJellyfin() throws {
        func offers(_ type: String, _ capabilities: ServerCapabilities = .jellyfin, isAdministrator: Bool = true) throws -> Bool {
            let title = try JSONDecoder().decode(BaseItemDto.self, from: Data("{\"Id\":\"m1\",\"Name\":\"Heat\",\"Type\":\"\(type)\"}".utf8))
            return ItemServerActions.resolve(
                for: title, capabilities: capabilities, isAdministrator: isAdministrator, onActiveServer: true).edit
        }
        for type in ["Movie", "Series", "Season", "Episode", "Video", "BoxSet"] { XCTAssertTrue(try offers(type), type) }
        for type in ["Person", "CollectionFolder", "Folder", "TvChannel", "Playlist", "New"] { XCTAssertFalse(try offers(type), type) }
        XCTAssertFalse(try offers("Movie", isAdministrator: false))
        XCTAssertFalse(try offers("Movie", .plex))
    }

    /// The actions go through the active server's client, and admin rights
    /// are known only there: a page pinned to another server offers neither.
    func testAPagePinnedToAnotherServerOffersNeither() throws {
        let actions = ItemServerActions.resolve(for: try item(canDelete: true), capabilities: .jellyfin,
                                                isAdministrator: true, onActiveServer: false)
        XCTAssertEqual(actions, ItemServerActions(refreshMetadata: false, delete: false, edit: false))
    }

    /// The title page's own fetch asks for CanDelete, or Delete never shows.
    func testTheItemFetchAsksForCanDelete() async throws {
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        defer { JellyfinClient.testURLProtocolClasses = [] }
        JellyfinRouteStub.routes["GET /Users/me/Items/m1"] = (200, #"{"Id":"m1","Name":"Heat","Type":"Movie","CanDelete":true}"#)
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "token", userId: "me")

        let fetched = try await client.getItem(itemId: "m1")

        XCTAssertEqual(fetched.canDelete, true)
        let fields = try XCTUnwrap(JellyfinRouteStub.requests("GET", "/Users/me/Items/m1").first?.query["Fields"])
        XCTAssertTrue(fields.split(separator: ",").contains("CanDelete"), fields)
    }
}
