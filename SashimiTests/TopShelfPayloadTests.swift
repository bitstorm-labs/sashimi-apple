import XCTest
@testable import Sashimi

/// The app writes `TopShelfItem`s and the extension reads them back through the
/// same type, so the keys cannot drift apart.
final class TopShelfPayloadTests: XCTestCase {
    private var defaults = UserDefaults.standard
    private var suiteName = ""

    override func setUp() {
        super.setUp()
        suiteName = "TopShelfPayloadTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName) ?? .standard
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private let sample = TopShelfItem(
        id: "ep1", name: "Show",
        imageURL: "https://host.example/Items/ep1/Images/Backdrop", progress: 0.4
    )

    func testStoredItemsLoadBackIdentically() {
        let other = TopShelfItem(id: "m1", name: "Movie", imageURL: "https://host.example/m1", progress: 0)
        TopShelfItem.store([sample, other], in: defaults)

        XCTAssertEqual(TopShelfItem.load(from: defaults), [sample, other])
    }

    func testStorageIsAnArrayOfPlistDictionaries() {
        TopShelfItem.store([sample], in: defaults)

        let rows = defaults.array(forKey: TopShelfItem.defaultsKey) as? [[String: Any]]
        XCTAssertEqual(rows?.count, 1)
        XCTAssertEqual(rows?.first?["id"] as? String, "ep1")
        XCTAssertEqual(rows?.first?["progress"] as? Double, 0.4)
    }

    func testStoringNothingEmptiesTheShelf() {
        TopShelfItem.store([sample], in: defaults)
        TopShelfItem.store([], in: defaults)

        XCTAssertTrue(TopShelfItem.load(from: defaults).isEmpty)
    }

    func testRowsMissingARequiredFieldAreDropped() {
        defaults.set([["id": "stale-row"], sample.propertyList], forKey: TopShelfItem.defaultsKey)

        XCTAssertEqual(TopShelfItem.load(from: defaults), [sample])
    }

    /// Rows an earlier version left in the app group still show after an update.
    func testARowWithTheOldSubtitleAndTypeStillLoads() {
        let old = sample.propertyList.merging(["subtitle": "Show • S1:E2", "type": "Episode"]) { current, _ in current }
        defaults.set([old], forKey: TopShelfItem.defaultsKey)

        XCTAssertEqual(TopShelfItem.load(from: defaults), [sample])
    }

    func testActionURLsUseTheAppScheme() {
        XCTAssertEqual(sample.playURL?.absoluteString, "sashimi://play/ep1")
        XCTAssertEqual(sample.displayURL?.absoluteString, "sashimi://item/ep1")
    }

    func testCodableRoundTrip() throws {
        let data = try JSONEncoder().encode(sample)
        XCTAssertEqual(try JSONDecoder().decode(TopShelfItem.self, from: data), sample)
    }
}
