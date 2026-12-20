import XCTest
@testable import Sashimi

final class SignInInputTests: XCTestCase {
    func testPastedWhitespaceIsDroppedFromTheAddressAndUsername() {
        XCTAssertEqual(SignInInput.trimmed(" http://server.local:8096 \n"), "http://server.local:8096")
        XCTAssertNotNil(URL(string: SignInInput.trimmed("http://server.local ")))
        XCTAssertEqual(SignInInput.trimmed("sam "), "sam")
        XCTAssertEqual(SignInInput.trimmed("   "), "")
    }
}
