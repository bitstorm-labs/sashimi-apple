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
        XCTAssertEqual(BitrateLadder.options[3].mobileTitle, "4K (40 Mbps)")
        XCTAssertEqual(BitrateLadder.options[4].tvTitle, "4K - 20 Mbps")
        XCTAssertEqual(BitrateLadder.options[5].mobileTitle, "1080p (8 Mbps)")
        XCTAssertEqual(BitrateLadder.options[6].tvTitle, "720p - 4 Mbps")
        XCTAssertEqual(BitrateLadder.options[7].tvTitle, "720p - 2 Mbps")
        XCTAssertEqual(BitrateLadder.options[8].tvTitle, "480p - 1 Mbps")
        XCTAssertEqual(BitrateLadder.options[9].tvTitle, "360p - 720 kbps")
    }

    /// The label's resolution is the real cap: 20 Mbps and up never cap.
    func testWidthCapIsTheLabelsResolution() {
        XCTAssertEqual(BitrateLadder.options.map(\.maxWidth),
                       [nil, nil, nil, nil, nil, 1920, 1280, 1280, 854, 640])
        XCTAssertNil(BitrateLadder.maxWidth(forBitrate: 0))
        XCTAssertNil(BitrateLadder.maxWidth(forBitrate: 20_000_000))
        XCTAssertEqual(BitrateLadder.maxWidth(forBitrate: 8_000_000), 1920)
        XCTAssertEqual(BitrateLadder.maxWidth(forBitrate: 4_000_000), 1280)
        // Off the list maps down first: 10 Mbps is the 8 Mbps option.
        XCTAssertEqual(BitrateLadder.maxWidth(forBitrate: 10_000_000), 1920)
        XCTAssertEqual(BitrateLadder.maxWidth(forBitrate: 3_000_000), 1280)
    }

    /// The player's Quality menu has the same steps and caps as Settings.
    func testQualityMenuMatchesTheList() {
        let menu = QualityOption.standardTiers + QualityOption.lowBandwidthTiers
        let tiers = menu.filter { $0 != .auto }
        XCTAssertEqual(tiers.map { $0.maxBitrate }, BitrateLadder.options.dropFirst().map { $0.bitrate })
        XCTAssertEqual(tiers.map { $0.maxWidth }, BitrateLadder.options.dropFirst().map { $0.maxWidth })
        XCTAssertEqual(tiers.map { $0.displayName }, BitrateLadder.options.dropFirst().compactMap { $0.tier })
    }

    /// Auto in the player defers to the Settings cap, and the cap's label
    /// decides the width; a session tier brings its own.
    @MainActor func testRequestWidthFollowsSettingsAndTier() {
        let key = "maxBitrate"
        let previous = UserDefaults.standard.object(forKey: key)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        let model = PlayerViewModel(client: JellyfinClient())
        let settings = PlaybackSettings.shared

        settings.maxBitrate = 8_000_000
        XCTAssertEqual(model.requestWidth(maxBitrate: nil, maxWidth: nil), 1920)
        settings.maxBitrate = 20_000_000
        XCTAssertNil(model.requestWidth(maxBitrate: nil, maxWidth: nil), "4K never caps")
        settings.maxBitrate = 0
        XCTAssertNil(model.requestWidth(maxBitrate: nil, maxWidth: nil))

        settings.maxBitrate = 1_000_000
        model.selectedQuality = .quality4K20
        XCTAssertNil(model.requestWidth(maxBitrate: nil, maxWidth: nil), "a 4K tier beats the Settings cap's width")
        model.selectedQuality = .quality720p
        XCTAssertEqual(model.requestWidth(maxBitrate: nil, maxWidth: nil), 1280)
        model.selectedQuality = .original
        XCTAssertNil(model.requestWidth(maxBitrate: nil, maxWidth: nil), "Original has no cap at all")
        model.selectedQuality = .auto
        XCTAssertEqual(model.requestWidth(maxBitrate: nil, maxWidth: 640), 640, "an explicit width wins")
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
