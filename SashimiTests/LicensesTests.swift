import XCTest
@testable import Sashimi

final class LicensesTests: XCTestCase {
    func testEveryBundledComponentHasItsLicenceText() throws {
        let names = Set(OpenSourceComponent.bundled.map(\.name))
        XCTAssertTrue(names.isSuperset(of: ["mpv", "FFmpeg", "libplacebo", "libass", "MoltenVK"]))
        XCTAssertTrue(names.isSuperset(of: ["GnuTLS", "Nettle", "GMP", "OpenSSL", "glslang", "SPIRV-Tools", "SPIRV-Cross"]))
        for component in OpenSourceComponent.bundled {
            let url = try XCTUnwrap(Bundle.main.url(forResource: component.resource, withExtension: "txt"), component.name)
            XCTAssertFalse(try String(contentsOf: url).isEmpty, component.name)
        }
    }

    func testGnuTLSIsLGPLv2Text() throws {
        let gnutls = try XCTUnwrap(OpenSourceComponent.bundled.first { $0.name == "GnuTLS" })
        XCTAssertEqual(gnutls.licence, "LGPL-2.1-or-later")
        let url = try XCTUnwrap(Bundle.main.url(forResource: gnutls.resource, withExtension: "txt"))
        XCTAssertTrue(try String(contentsOf: url).contains("Version 2.1, February 1999"))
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
