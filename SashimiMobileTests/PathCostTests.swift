import XCTest
@testable import SashimiMobile

/// What counts as a network that costs the viewer data.
final class PathCostTests: XCTestCase {
    private func cost(
        expensive: Bool = false, constrained: Bool = false, cellular: Bool = false, wifi: Bool = false, wired: Bool = false
    ) -> PathCost {
        PathCost(isExpensive: expensive, isConstrained: constrained, usesCellular: cellular, usesWiFi: wifi, usesWiredEthernet: wired)
    }

    /// 5G with "Allow More Data" reports itself as not expensive.
    func testCellularAloneIsMeteredEvenWhenItSaysItIsNotExpensive() {
        XCTAssertTrue(cost(cellular: true).isMetered)
        XCTAssertTrue(cost(cellular: true).isExpensive, "shown as cellular, not Low Data Mode")
        XCTAssertTrue(cost(expensive: true, cellular: true).isMetered)
    }

    func testHomeWiFiIsNotMeteredWhenCellularIsReportedToo() {
        XCTAssertFalse(cost(wifi: true).isMetered)
        XCTAssertFalse(cost(cellular: true, wifi: true).isMetered)
    }

    func testAPersonalHotspotIsMetered() {
        XCTAssertTrue(cost(expensive: true, wifi: true).isExpensive)
        XCTAssertTrue(cost(expensive: true, wifi: true).isMetered)
    }

    func testEthernetIsNotMetered() {
        XCTAssertFalse(cost(wired: true).isMetered)
        XCTAssertFalse(cost(cellular: true, wired: true).isMetered)
    }

    func testLowDataModeIsMeteredButNotExpensive() {
        let lowData = cost(constrained: true, wifi: true)
        XCTAssertTrue(lowData.isMetered)
        XCTAssertFalse(lowData.isExpensive)
        XCTAssertTrue(lowData.isConstrained)
    }
}
