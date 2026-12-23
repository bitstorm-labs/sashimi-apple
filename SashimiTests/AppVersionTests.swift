import XCTest
@testable import Sashimi

final class AppVersionTests: XCTestCase {
    private func label(_ version: String?, beta: String?) -> String {
        var info: [String: Any] = [:]
        info["CFBundleShortVersionString"] = version
        info[AppVersion.betaKey] = beta
        return AppVersion(info: info).label
    }

    func testATestBuildShowsItsBetaNumber() {
        XCTAssertEqual(label("1.7.0", beta: "3"), "1.7.0 (beta 3)")
        XCTAssertEqual(label("1.7.0", beta: "12"), "1.7.0 (beta 12)")
    }

    func testABuildWithoutATagShowsJustTheVersion() {
        XCTAssertEqual(label("1.7.0", beta: ""), "1.7.0")
        XCTAssertEqual(label("1.7.0", beta: nil), "1.7.0")
        XCTAssertEqual(label("1.7.0", beta: "$(SASHIMI_BETA)"), "1.7.0")
    }

    /// The deploy fills the key through a build setting; without the key in
    /// Info.plist the number would never reach Settings.
    func testTheAppCarriesTheBetaKeyEmptyInALocalBuild() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: AppVersion.betaKey) as? String, "")
        XCTAssertEqual(AppVersion.current.label, Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
    }
}
