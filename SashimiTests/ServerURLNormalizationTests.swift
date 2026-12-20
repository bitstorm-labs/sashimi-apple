import XCTest
@testable import Sashimi

/// Sign-in (tvOS and iOS forms) and Edit Server share `ServerEditRequest.normalize`,
/// so an address that saves in one is stored identically by the other.
final class ServerURLNormalizationTests: XCTestCase {
    func testBareHostGetsHTTPSAndLosesTrailingSlashes() {
        let url = ServerEditRequest.normalize("  jelly.local:8096//  ")
        XCTAssertEqual(url?.absoluteString, "https://jelly.local:8096")
    }

    func testSchemeIsMatchedCaseInsensitively() {
        let url = ServerEditRequest.normalize("HTTP://10.0.0.5:8096/")
        XCTAssertEqual(url?.scheme?.lowercased(), "http")
        XCTAssertEqual(url?.host, "10.0.0.5")
        XCTAssertEqual(url?.port, 8096)
    }

    func testNormalizingIsIdempotent() throws {
        let once = try XCTUnwrap(ServerEditRequest.normalize("Jelly.Local/"))
        XCTAssertEqual(ServerEditRequest.normalize(once), once)
    }

    func testRequestStoresTheNormalizedURL() throws {
        let request = ServerEditRequest(
            nameOverride: nil,
            serverURL: try XCTUnwrap(URL(string: "https://jelly.local/")),
            username: "u",
            password: nil
        )
        XCTAssertEqual(request.serverURL, ServerEditRequest.normalize("https://jelly.local/"))
    }

    func testRejectsEmptyAndHostlessAddresses() {
        XCTAssertNil(ServerEditRequest.normalize(""))
        XCTAssertNil(ServerEditRequest.normalize("   "))
        XCTAssertNil(ServerEditRequest.normalize("https://"))
    }
}
