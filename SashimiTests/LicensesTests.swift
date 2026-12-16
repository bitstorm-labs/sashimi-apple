import XCTest
@testable import Sashimi

final class LicensesTests: XCTestCase {
    func testEveryBundledComponentHasItsLicenceText() throws {
        let names = Set(OpenSourceComponent.bundled.map(\.name))
        XCTAssertTrue(names.isSuperset(of: ["mpv", "FFmpeg", "libplacebo", "libass", "MoltenVK"]))
        XCTAssertTrue(names.isSuperset(of: ["GnuTLS", "Nettle", "GMP", "OpenSSL"]))
        for component in OpenSourceComponent.bundled {
            let url = try XCTUnwrap(Bundle.main.url(forResource: component.resource, withExtension: "txt"), component.name)
            XCTAssertFalse(try String(contentsOf: url).isEmpty, component.name)
        }
    }

    func testComponentNamesAreUnique() {
        let names = OpenSourceComponent.bundled.map(\.name)
        XCTAssertEqual(names.count, Set(names).count)
    }

    func testPlayerRowHiddenUntilEnabled() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LicensesTests-\(UUID().uuidString)"))
        XCTAssertFalse(PlayerEngineSettingsView.isOffered(in: defaults))
        defaults.set(true, forKey: "showPlayerEngineSetting")
        XCTAssertTrue(PlayerEngineSettingsView.isOffered(in: defaults))
    }

    func testRelinkNoticeNamesSourceRepoAndStaticLinking() {
        let notice = LicensesView.relinkNotice
        XCTAssertTrue(notice.contains("https://github.com/bitstorm-labs/sashimi-apple"))
        XCTAssertTrue(notice.localizedCaseInsensitiveContains("statically linked"))
    }
}
