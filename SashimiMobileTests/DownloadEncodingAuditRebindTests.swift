import XCTest
@testable import SashimiMobile

/// #995: binding a legacy download ("legacy:<id>") to the active server
/// changes its record ID to "<server>:<id>". Builds before the fix did not
/// carry its encoding-audit entry over, so a good High/Medium/Low file was
/// flagged "saved at very low quality" with an offer to delete it and
/// download it again.
final class DownloadEncodingAuditRebindTests: XCTestCase {
    func testAGoodFileReboundByAnEarlierBuildIsNotFlaggedLowQuality() {
        XCTAssertFalse(DownloadEncodingAudit.needsRedownload(
            quality: .high, isComplete: true, recordID: "srv:item", fixedRecordIDs: ["legacy:item"]
        ))
    }

    func testAFileMadeByTheOldURLIsStillFlagged() {
        XCTAssertTrue(DownloadEncodingAudit.needsRedownload(
            quality: .high, isComplete: true, recordID: "srv:item", fixedRecordIDs: ["legacy:other"]
        ))
        XCTAssertFalse(DownloadEncodingAudit.needsRedownload(
            quality: .original, isComplete: true, recordID: "srv:item", fixedRecordIDs: []
        ))
    }
}
