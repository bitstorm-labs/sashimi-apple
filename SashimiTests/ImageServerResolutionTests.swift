import XCTest
@testable import Sashimi

/// Which server an item image is asked from (#994). A view naming a saved
/// server the device no longer has used to ask the ACTIVE server for that
/// server's item ids.
final class ImageServerResolutionTests: XCTestCase {
    private let saved = ServerConfig(id: "s1", name: "s1", url: URL(string: "https://s1.example") ?? URL(fileURLWithPath: "/"),
                                     username: "user", userId: "user-id")

    func testNoServerNamedMeansTheActiveOne() {
        XCTAssertEqual(ImageServerResolution.resolve(serverURL: nil, serverID: nil, servers: [saved]), .active)
    }

    func testASavedServerIsUsed() {
        XCTAssertEqual(ImageServerResolution.resolve(serverURL: nil, serverID: "s1", servers: [saved]), .server(saved.url))
    }

    func testAnExplicitURLWins() throws {
        let url = try XCTUnwrap(URL(string: "https://other.example"))
        XCTAssertEqual(ImageServerResolution.resolve(serverURL: url, serverID: "s1", servers: [saved]), .server(url))
    }

    func testAnUnknownServerHasNoURLRatherThanTheActiveOne() {
        let resolution = ImageServerResolution.resolve(serverURL: nil, serverID: "gone", servers: [saved])
        XCTAssertEqual(resolution, .unknownServer)
        XCTAssertNil(resolution.urlArgument, "no image to ask for")
        XCTAssertEqual(ImageServerResolution.active.urlArgument, .some(nil), "the active server")
    }
}
