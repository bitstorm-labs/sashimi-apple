import XCTest
@testable import Sashimi

final class CertificateStatusTests: XCTestCase {
    /// Both toggles off but the host trusted by hand: pinned, not "HTTPS".
    func testAPinnedHostIsNotShownAsPlainHTTPS() {
        XCTAssertTrue(CertificateStatus.isFullyValid(isHTTPS: true, allowSelfSigned: false, allowExpired: false, hostIsPinned: false))
        XCTAssertFalse(CertificateStatus.isFullyValid(isHTTPS: true, allowSelfSigned: false, allowExpired: false, hostIsPinned: true))
        XCTAssertFalse(CertificateStatus.isFullyValid(isHTTPS: true, allowSelfSigned: true, allowExpired: false, hostIsPinned: false))
        XCTAssertFalse(CertificateStatus.isFullyValid(isHTTPS: false, allowSelfSigned: false, allowExpired: false, hostIsPinned: false))
    }
}
