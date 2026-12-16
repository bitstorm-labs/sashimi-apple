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
        XCTAssertFalse(PlaybackSettings.isPlayerEngineSettingOffered(in: defaults))
        defaults.set(true, forKey: "showPlayerEngineSetting")
        XCTAssertTrue(PlaybackSettings.isPlayerEngineSettingOffered(in: defaults))
    }

    /// Final review 3: on tvOS one focusable text taller than the screen
    /// cannot be scrolled, so the text is shown a paragraph at a time.
    func testLicenceTextSplitsIntoParagraphsOnBlankLines() {
        let text = "  GNU LESSER GENERAL PUBLIC LICENSE\n  Version 2.1\n\n \t \n\n0. This applies\nto any library.\r\n\r\nEND\n\n"
        XCTAssertEqual(LicenseTextView.paragraphs(of: text), [
            "GNU LESSER GENERAL PUBLIC LICENSE\n  Version 2.1",
            "0. This applies\nto any library.",
            "END"
        ])
    }

    func testLongParagraphIsCutIntoScreenSizedBlocks() {
        let lines = (1...45).map { "line \($0)" }
        let blocks = LicenseTextView.paragraphs(of: lines.joined(separator: "\n"))
        XCTAssertEqual(blocks.map { $0.split(separator: "\n").count }, [20, 20, 5])
        XCTAssertEqual(blocks.joined(separator: "\n"), lines.joined(separator: "\n"))
    }

    func testEveryBundledLicenceSplitsIntoScreenSizedParagraphs() throws {
        for component in OpenSourceComponent.bundled {
            let url = try XCTUnwrap(Bundle.main.url(forResource: component.resource, withExtension: "txt"), component.name)
            let paragraphs = LicenseTextView.paragraphs(of: try String(contentsOf: url, encoding: .utf8))
            XCTAssertGreaterThan(paragraphs.count, 1, component.name)
            let longest = paragraphs.map { $0.split(separator: "\n").count }.max() ?? 0
            XCTAssertLessThanOrEqual(longest, LicenseTextView.maxLinesPerBlock, "\(component.name): a \(longest)-line paragraph cannot fit on screen")
        }
    }

    func testRelinkNoticeNamesSourceRepoAndStaticLinking() {
        let notice = LicensesView.relinkNotice
        XCTAssertTrue(notice.contains("https://github.com/bitstorm-labs/sashimi-apple"))
        XCTAssertTrue(notice.localizedCaseInsensitiveContains("statically linked"))
    }
}
