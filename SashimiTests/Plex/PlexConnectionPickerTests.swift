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

    // MARK: - Plain http is never trusted with the token when https exists

    func testLocalHTTPSBeatsLocalHTTPThatAnswersFirst() async {
        let http = "http://192.0.2.10:32400"
        let cs = [conn(http, local: true), conn(local, local: true)]
        let p = picker([http: (0.01, true), local: (0.3, true)], budget: 1.0)
        let picked = await p.pick(cs)
        XCTAssertEqual(picked?.uri.absoluteString, local)
    }

    func testHTTPNeverPickedWhenServerOffersHTTPS() async {
        // The https connection is dead; the http one answers. Still not picked:
        // an unauthenticated /identity answer over http proves nothing.
        let http = "http://192.0.2.10:32400"
        let cs = [conn(http, local: true), conn(remote)]
        let p = picker([http: (0.01, true), remote: (0.01, false)])
        let picked = await p.pick(cs)
        XCTAssertNil(picked)
    }

    func testOnlyRemoteHTTPIsNotPicked() async {
        let http = "http://198.51.100.7:32400"
        let cs = [conn(http)]
        let p = picker([http: (0.01, true)])
        let picked = await p.pick(cs)
        XCTAssertNil(picked)
    }

    func testOnlyHTTPRelayIsNotPicked() async {
        let http = "http://192.0.2.99:8080"
        let cs = [conn(http, local: true, relay: true)]
        let p = picker([http: (0.01, true)])
        let picked = await p.pick(cs)
        XCTAssertNil(picked)
    }

    func testOnlyLocalHTTPIsPicked() async {
        let http = "http://192.0.2.10:32400"
        let cs = [conn(http, local: true)]
        let p = picker([http: (0.01, true)])
        let picked = await p.pick(cs)
        XCTAssertEqual(picked?.uri.absoluteString, http)
    }

    func testEligibleKeepsOnlyHTTPSWhenAnyExists() {
        let http = conn("http://192.0.2.10:32400", local: true)
        let https = conn(local, local: true)
        XCTAssertEqual(PlexConnectionPicker.eligible([http, https]), [https])
        XCTAssertEqual(PlexConnectionPicker.eligible([http]), [http])
        XCTAssertEqual(PlexConnectionPicker.eligible([conn("http://198.51.100.7:32400")]), [])
    }
}

// MARK: - A LAN address listed as remote (task 20)

extension PlexConnectionPickerTests {
    /// A server's own LAN address added as a custom connection comes back
    /// from plex.tv as `local=false`, after the public one. Inside the remote
    /// tier a plex.direct host that encodes a private IPv4 comes first.
    func testPrivateAddressLeadsTheRemoteTier() {
        let publicRemote = conn("https://198-51-100-7.f00dcafe.plex.direct:32400")
        let lan = conn("https://192-168-1-20.f00dcafe.plex.direct:32400")
        let ten = conn("https://10-0-0-5.f00dcafe.plex.direct:32400")
        let carrier = conn("https://172-20-0-9.f00dcafe.plex.direct:32400")
        let notPrivate = conn("https://172-32-0-9.f00dcafe.plex.direct:32400")
        let ordered = PlexConnectionPicker.ordered([publicRemote, notPrivate, lan, ten, carrier, conn(local, local: true)])
        XCTAssertEqual(ordered.map(\.uri.absoluteString), [
            local, lan.uri.absoluteString, ten.uri.absoluteString, carrier.uri.absoluteString,
            publicRemote.uri.absoluteString, notPrivate.uri.absoluteString
        ])
    }

    func testPrivateRemoteBeatsPublicRemoteThatAnswersFirst() async {
        let publicRemote = "https://198-51-100-7.f00dcafe.plex.direct:32400"
        let lan = "https://192-168-1-20.f00dcafe.plex.direct:32400"
        let p = picker([publicRemote: (0.01, true), lan: (0.3, true)], budget: 1.0)
        let picked = await p.pick([conn(publicRemote), conn(lan)])
        XCTAssertEqual(picked?.uri.absoluteString, lan)
    }

    func testPublicRemoteStillWinsWhenThePrivateOneIsDead() async {
        let publicRemote = "https://198-51-100-7.f00dcafe.plex.direct:32400"
        let lan = "https://192-168-1-20.f00dcafe.plex.direct:32400"
        let p = picker([publicRemote: (0.01, true), lan: (0.05, false)], budget: 1.0)
        let picked = await p.pick([conn(publicRemote), conn(lan)])
        XCTAssertEqual(picked?.uri.absoluteString, publicRemote)
    }

    func testPrivateRuleNeverLetsHTTPIn() {
        let lanHTTP = conn("http://192-168-1-20.f00dcafe.plex.direct:32400")
        let publicRemote = conn("https://198-51-100-7.f00dcafe.plex.direct:32400")
        XCTAssertEqual(PlexConnectionPicker.eligible([lanHTTP, publicRemote]), [publicRemote])
    }
}
