import XCTest
@testable import Sashimi

final class MPVHeaderFieldsTests: XCTestCase {
    func testSameNameReplacesTheValue() {
        var fields = MPVHeaderFields()
        XCTAssertTrue(fields.merge(["X-Emby-Token: old"]))
        XCTAssertTrue(fields.merge(["x-emby-token: new", "X-Plex-Token: p"]))
        XCTAssertEqual(fields.lines, ["x-emby-token: new", "X-Plex-Token: p"])
    }

    func testUnchangedHeadersReportNoChange() {
        var fields = MPVHeaderFields()
        fields.merge(["X-Emby-Token: a"])
        XCTAssertFalse(fields.merge(["X-Emby-Token: a"]))
        XCTAssertFalse(fields.merge([]))
        XCTAssertEqual(fields.lines, ["X-Emby-Token: a"])
    }
}
