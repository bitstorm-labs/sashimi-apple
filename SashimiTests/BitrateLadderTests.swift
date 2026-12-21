import XCTest
@testable import Sashimi

final class BitrateLadderTests: XCTestCase {
    func testListValuesAndOrder() {
        XCTAssertEqual(BitrateLadder.options.map(\.bitrate),
                       [0, 120_000_000, 80_000_000, 40_000_000, 20_000_000, 8_000_000,
                        4_000_000, 2_000_000, 1_000_000, 720_000])
    }

    func testTitles() {
        XCTAssertEqual(BitrateLadder.options[2].tvTitle, "4K - 80 Mbps")
        XCTAssertEqual(BitrateLadder.options[3].mobileTitle, "1080p (40 Mbps)")
        XCTAssertEqual(BitrateLadder.options[9].tvTitle, "360p - 720 kbps")
    }

    func testListedValuesMapToThemselves() {
        for option in BitrateLadder.options {
            XCTAssertEqual(BitrateLadder.mapped(option.bitrate), option.bitrate)
        }
    }

    func testMappings() {
        XCTAssertEqual(BitrateLadder.mapped(3_000_000), 4_000_000)
        XCTAssertEqual(BitrateLadder.mapped(10_000_000), 8_000_000)
        XCTAssertEqual(BitrateLadder.mapped(30_000_000), 20_000_000)
        XCTAssertEqual(BitrateLadder.mapped(100_000_000), 80_000_000)
        XCTAssertEqual(BitrateLadder.mapped(500_000_000), 120_000_000)
        XCTAssertEqual(BitrateLadder.mapped(2_500_000), 2_000_000)
        XCTAssertEqual(BitrateLadder.mapped(500_000), 720_000)
        XCTAssertEqual(BitrateLadder.mapped(0), 0)
        XCTAssertEqual(BitrateLadder.mapped(-5), 0)
    }

    func testWriteBackHappensOnce() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BitrateLadderTests"))
        defaults.removePersistentDomain(forName: "BitrateLadderTests")
        defer { defaults.removePersistentDomain(forName: "BitrateLadderTests") }

        XCTAssertFalse(BitrateLadder.migrateStored(in: defaults), "nothing stored: nothing written")
        XCTAssertNil(defaults.object(forKey: "maxBitrate"))

        defaults.set(3_000_000, forKey: "maxBitrate")
        XCTAssertTrue(BitrateLadder.migrateStored(in: defaults))
        XCTAssertEqual(defaults.integer(forKey: "maxBitrate"), 4_000_000)
        XCTAssertFalse(BitrateLadder.migrateStored(in: defaults), "second read does not write")

        defaults.set(40_000_000, forKey: "maxBitrate")
        XCTAssertFalse(BitrateLadder.migrateStored(in: defaults), "a listed value is left alone")
    }

    /// The real PlaybackSettings reads UserDefaults.standard; a saved 3 Mbps
    /// comes up as the 4 Mbps option.
    @MainActor func testPlaybackSettingsMapsOnRead() {
        let previous = UserDefaults.standard.object(forKey: "maxBitrate")
        defer {
            if let previous {
                UserDefaults.standard.set(previous, forKey: "maxBitrate")
            } else {
                UserDefaults.standard.removeObject(forKey: "maxBitrate")
            }
        }
        UserDefaults.standard.set(3_000_000, forKey: "maxBitrate")
        XCTAssertEqual(PlaybackSettings().maxBitrate, 4_000_000)
        XCTAssertEqual(UserDefaults.standard.integer(forKey: "maxBitrate"), 4_000_000)
    }
}
