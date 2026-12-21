import XCTest
@testable import SashimiMobile

/// The retry store, the progress maps and the list identity must all agree on
/// one record key, or a retry entry or progress ring is filed under a key the
/// record never reads back.
final class DownloadRecordKeyTests: XCTestCase {
    func testRecordAndRetryStoreUseTheSharedKey() {
        let record = DownloadedItem(itemId: "item", name: "Episode", itemType: .episode, quality: .high)
        record.serverID = "server-1"

        XCTAssertEqual(record.recordID, DownloadRecordKey.make(itemId: "item", serverID: "server-1"))
        XCTAssertEqual(DownloadRetryStore.key(itemId: "item", serverID: "server-1"), record.recordID)
    }

    func testRecordsWithoutAServerShareTheLegacyNamespace() {
        let record = DownloadedItem(itemId: "item", name: "Episode", itemType: .episode, quality: .high)
        record.serverID = nil

        XCTAssertEqual(record.recordID, "legacy:item")
        XCTAssertEqual(DownloadRetryStore.key(itemId: "item", serverID: nil), "legacy:item")
    }
}
