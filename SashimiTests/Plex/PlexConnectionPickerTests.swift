import XCTest
@testable import Sashimi

final class PlexConnectionPickerTests: XCTestCase {
    private func conn(_ uri: String, local: Bool = false, relay: Bool = false) -> PlexConnectionInfo {
        PlexConnectionInfo(uri: URL(string: uri) ?? URL(fileURLWithPath: "/"), isLocal: local, isRelay: relay)
    }

    private let local = "https://192-0-2-10.abc.plex.direct:32400"
    private let remote = "https://198-51-100-7.abc.plex.direct:32400"
    private let relay = "https://192-0-2-99.abc.plex.direct:8443"

    /// Fake probe: per-URI (delay, alive). Unknown URIs are dead immediately.
    private func picker(_ table: [String: (Double, Bool)], budget: Double = 0.5) -> PlexConnectionPicker {
        PlexConnectionPicker(budget: .seconds(budget)) { url in
            guard let (delay, alive) = table[url.absoluteString] else { return false }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return false }
            return alive
        }
    }

    func testOrderIsLocalThenPlexDirectThenRelay() {
        // Every connection is a plex.direct https URL; only the flags differ.
        let cs = [conn(relay, relay: true), conn(remote), conn(local, local: true)]
        let ordered = PlexConnectionPicker.ordered(cs).map(\.uri.absoluteString)
        XCTAssertEqual(ordered, [local, remote, relay])
        XCTAssertEqual(PlexConnectionPicker.tier(cs[0]), .relay)
        XCTAssertEqual(PlexConnectionPicker.tier(cs[1]), .remoteHTTPS)
        XCTAssertEqual(PlexConnectionPicker.tier(cs[2]), .local)
    }

    func testOrderPrefersHTTPSWithinTierAndKeepsOriginalOrder() {
        let a = conn("http://192.0.2.1:32400", local: true)
        let b = conn("https://192.0.2.2:32400", local: true)
        let c = conn("https://192.0.2.3:32400", local: true)
        XCTAssertEqual(PlexConnectionPicker.ordered([a, b, c]), [b, c, a])
    }

    func testLocalWinsEvenWhenRemoteAnswersFirst() async {
        let cs = [conn(remote), conn(local, local: true)]
        // Budget 1.0 s vs local 0.4 s: wide margin so a loaded CI simulator can't flake it.
        let p = picker([remote: (0.05, true), local: (0.4, true)], budget: 1.0)
        let picked = await p.pick(cs)
        XCTAssertEqual(picked?.uri.absoluteString, local)
    }

    func testFallsBackToRelayWhenOthersDead() async {
        let cs = [conn(local, local: true), conn(remote), conn(relay, relay: true)]
        let p = picker([local: (0.05, false), remote: (0.05, false), relay: (0.1, true)])
        let picked = await p.pick(cs)
        XCTAssertEqual(picked?.uri.absoluteString, relay)
    }

    func testSlowOnlyConnectionStillChosenAfterBudget() async {
        let cs = [conn(remote)]
        let p = picker([remote: (1.0, true)], budget: 0.5)
        let picked = await p.pick(cs)
        XCTAssertEqual(picked?.uri.absoluteString, remote)
    }

    func testAllDeadReturnsNil() async {
        let cs = [conn(local, local: true), conn(remote)]
        let p = picker([local: (0.05, false), remote: (0.05, false)])
        let picked = await p.pick(cs)
        XCTAssertNil(picked)
    }
}
