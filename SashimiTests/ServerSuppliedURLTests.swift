import XCTest
@testable import Sashimi

/// Addresses a Jellyfin plugin or Seerr hands over as strings go straight
/// into image loads or a YouTube link; only plain web addresses and real
/// video ids get through.
final class ServerSuppliedURLTests: XCTestCase {
    func testRemoteImageURLAcceptsOnlyWebAddresses() {
        XCTAssertEqual(RemoteImageURL.parse("https://image.tmdb.org/t/p/w500/a.jpg")?.host, "image.tmdb.org")
        XCTAssertNotNil(RemoteImageURL.parse("http://192.168.1.5:8096/Items/1/Images/Primary"))
        for bad in ["file:///etc/hosts", "data:image/png;base64,AAAA", "sashimi://play/1", "javascript:alert(1)",
                    "https://user:pass@image.test/a.jpg", "/relative/poster.jpg", "https://", ""] {
            XCTAssertNil(RemoteImageURL.parse(bad), bad)
        }
        XCTAssertNil(RemoteImageURL.parse(nil))
    }

    func testWatchlistPostersDropNonWebAddresses() throws {
        let entry = try JSONDecoder().decode(WatchlistEntry.self, from: Data(#"""
            {"id":"e1","type":"Movie","title":"Dune","posterUrl":"file:///private/var/mobile/x.png"}
            """#.utf8))
        XCTAssertNil(entry.posterURL)

        let details = try JSONDecoder().decode(WatchlistTitleDetails.self, from: Data(#"""
            {"type":"Movie","title":"Dune","posterUrl":"custom-scheme://x","backdropUrl":"https://image.tmdb.org/b.jpg"}
            """#.utf8))
        XCTAssertNil(details.posterURL)
        XCTAssertEqual(details.backdropURL?.absoluteString, "https://image.tmdb.org/b.jpg")
    }

    func testSeerrAvatarJoinsCleanlyAndRefusesOddAddresses() throws {
        let server = try XCTUnwrap(URL(string: "https://seerr.test/"))
        XCTAssertEqual(SeerrRequestUser(id: 1, avatar: "/avatarproxy/1").avatarURL(server: server)?.absoluteString,
                       "https://seerr.test/avatarproxy/1")
        XCTAssertNil(SeerrRequestUser(id: 2, avatar: "//elsewhere.test/a.png").avatarURL(server: server))
        XCTAssertNil(SeerrRequestUser(id: 3, avatar: "https://u:p@elsewhere.test/a.png").avatarURL(server: server))
    }

    func testTrailerKeyMustLookLikeAYouTubeId() {
        XCTAssertNotNil(SeerrTrailer.url(key: "dQw4w9WgXcQ"))
        XCTAssertNotNil(SeerrTrailer.url(key: "a-b_c123"))
        for bad in ["abc", "dQw4w9WgXcQ&list=x", "../watch", "id?x=1", "id/other", "id#frag", "id with space",
                    String(repeating: "a", count: 21)] {
            XCTAssertNil(SeerrTrailer.url(key: bad), bad)
        }
    }
}
