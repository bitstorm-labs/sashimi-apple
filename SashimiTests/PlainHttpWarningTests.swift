import XCTest
@testable import Sashimi

/// Which sign-in addresses get the "unencrypted connection" question before
/// the password goes out (same rule as Roku's PlainHttp).
final class PlainHttpWarningTests: XCTestCase {
    private func warns(_ string: String) -> Bool {
        PlainHttpWarning.needsWarning(URL(string: string))
    }

    func testPlainHttpOffTheLocalNetworkWarns() {
        XCTAssertTrue(warns("http://203.0.113.7:8096"))
        XCTAssertTrue(warns("http://jellyfin.example.com"))
        XCTAssertTrue(warns("HTTP://8.8.8.8"))
        XCTAssertTrue(warns("http://2130706433:8096"), "a numeric host in disguise is not a LAN name")
    }

    func testLocalAndEncryptedAddressesDoNotWarn() {
        for address in ["http://192.168.1.20:8096", "http://10.0.0.5", "http://172.16.4.2", "http://169.254.3.3",
                        "http://127.0.0.1:8096", "http://jellyfin.local:8096", "http://nas:8096", "http://[fd00::1]:8096",
                        "https://203.0.113.7:8920", "https://jellyfin.example.com"] {
            XCTAssertFalse(warns(address), address)
        }
        XCTAssertFalse(PlainHttpWarning.needsWarning(nil))
    }

    func testMessageNamesTheHostNotTheWholeAddress() throws {
        let url = try XCTUnwrap(URL(string: "http://user:secret@203.0.113.7:8096/jellyfin"))
        let message = PlainHttpWarning.message(url)
        XCTAssertTrue(message.contains("203.0.113.7"), message)
        XCTAssertFalse(message.contains("secret"), message)
    }

    func testServerListShowsTheAddressWithoutUserInfo() throws {
        let withCredentials = ServerConfig(
            id: "s1", name: "s1", url: try XCTUnwrap(URL(string: "https://user:secret@media.example.test:8920/jf")),
            username: "tester", userId: "u1"
        )
        XCTAssertEqual(withCredentials.displayAddress, "https://media.example.test:8920/jf")
        let plain = ServerConfig(
            id: "s2", name: "s2", url: try XCTUnwrap(URL(string: "http://192.168.1.5:8096")), username: "tester", userId: "u2"
        )
        XCTAssertEqual(plain.displayAddress, "http://192.168.1.5:8096")
        XCTAssertFalse(ServerListRow.subtitle(for: withCredentials).contains("secret"))
    }
}
