import XCTest
@testable import Sashimi

/// The Requests address the Jellyfin server sets (Sashimi Lists' config)
/// receives the viewer's Plex token or Seerr password, so it is never used
/// silently: plain http only on the local network, and the first sign-in to
/// each such address waits for the viewer's yes.
@MainActor
final class SeerrServerSetAddressTests: XCTestCase {
    private var credentials = InMemorySeerrCredentials()
    private var defaults = SeerrFixtures.defaults()

    override func setUp() {
        super.setUp()
        SeerrStubServer.reset()
        SeerrClient.testURLProtocolClasses = [SeerrStubServer.self]
        credentials = InMemorySeerrCredentials()
        defaults = SeerrFixtures.defaults()
    }

    override func tearDown() {
        SeerrClient.testURLProtocolClasses = []
        super.tearDown()
    }

    private func session(plexToken: String? = nil) -> SeerrSession {
        SeerrSession(defaults: defaults, credentials: credentials, pollInterval: .zero,
                     plexAccount: FakePlexAccount(token: plexToken))
    }

    private var signInRequests: Int {
        SeerrStubServer.requests("POST", "/api/v1/auth/local").count
            + SeerrStubServer.requests("POST", "/api/v1/auth/plex").count
            + SeerrStubServer.requests("POST", "/api/v2/pins").count
    }

    private func stubSignIns() {
        SeerrStubServer.on("POST", "/api/v1/auth/local", body: SeerrFixtures.user(), headers: ["Set-Cookie": SeerrFixtures.setCookie])
        SeerrStubServer.on("POST", "/api/v1/auth/plex", body: SeerrFixtures.user(), headers: ["Set-Cookie": SeerrFixtures.setCookie])
        SeerrStubServer.on("POST", "/api/v2/pins", status: 201, body: "{\"id\":42,\"code\":\"K7QF\"}")
    }

    func testPlainHttpOffTheLocalNetworkIsIgnored() async throws {
        let session = session()

        await session.setServerManagedAddress(try XCTUnwrap(URL(string: "http://requests.example.com")))

        XCTAssertFalse(session.isServerAddressManaged)
        XCTAssertNil(session.serverURL)
        XCTAssertNil(defaults.string(forKey: "seerr.managedServerURL"))
    }

    func testAnIgnoredAddressSavedByAnEarlierVersionIsNotUsedAtLaunch() {
        defaults.set("http://requests.example.com", forKey: "seerr.managedServerURL")
        defaults.set("https://mine.example.com", forKey: "seerr.serverURL")

        let session = session()

        XCTAssertFalse(session.isServerAddressManaged)
        XCTAssertEqual(session.serverURL?.absoluteString, "https://mine.example.com")
    }

    func testPlainHttpOnTheLocalNetworkAndHttpsAreAccepted() async throws {
        let session = session()

        await session.setServerManagedAddress(try XCTUnwrap(URL(string: "http://192.168.1.20:5055")))
        XCTAssertTrue(session.isServerAddressManaged)
        XCTAssertEqual(session.serverURL?.absoluteString, "http://192.168.1.20:5055")

        await session.setServerManagedAddress(SeerrFixtures.server)
        XCTAssertTrue(session.isServerAddressManaged)
        XCTAssertEqual(session.serverURL, SeerrFixtures.server)
    }

    func testNoCredentialReachesAServerSetAddressBeforeTheViewerAgrees() async throws {
        stubSignIns()
        let session = session(plexToken: "plex-token")
        await session.setServerManagedAddress(SeerrFixtures.server)
        XCTAssertTrue(session.needsAddressConfirmation)

        await session.signInLocal(email: "mom@example.com", password: "pw")
        let usedSharedAccount = await session.signInWithSharedPlexAccount()
        let pin = await session.beginPlexSignIn(strong: false)

        XCTAssertFalse(usedSharedAccount)
        XCTAssertNil(pin)
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(signInRequests, 0, "no password, Plex token or PIN before the viewer's yes")

        XCTAssertTrue(session.confirmServerAddress(SeerrFixtures.server))
        XCTAssertFalse(session.needsAddressConfirmation)
        let signedIn = await session.signInWithSharedPlexAccount()

        XCTAssertTrue(signedIn)
        XCTAssertTrue(session.isActive)
        XCTAssertEqual(SeerrStubServer.requests("POST", "/api/v1/auth/plex").first?.json?["authToken"] as? String, "plex-token")
    }

    /// The server changes the address while the question is up: the yes
    /// covers only the address that was shown, and nothing is sent to the
    /// new one.
    func testAYesCoversOnlyTheAddressThatWasShown() async throws {
        stubSignIns()
        let session = session(plexToken: "plex-token")
        await session.setServerManagedAddress(SeerrFixtures.server)
        let shown = try XCTUnwrap(session.serverURL)

        await session.setServerManagedAddress(try XCTUnwrap(URL(string: "https://swapped.example.com")))
        XCTAssertFalse(session.confirmServerAddress(shown), "the address changed under the question")

        await session.signInLocal(email: "mom@example.com", password: "pw")
        let usedSharedAccount = await session.signInWithSharedPlexAccount()

        XCTAssertFalse(usedSharedAccount)
        XCTAssertTrue(session.needsAddressConfirmation)
        XCTAssertEqual(signInRequests, 0)
    }

    /// Plain http from the server is accepted only for an address that is
    /// local by its own form, never one that merely resolves locally.
    func testOnlyLiteralLocalAddressesMayUsePlainHttp() throws {
        let refused = [
            "http://2130706433", "http://0x7f000001", "http://017700000001", "http://010.0.0.1", "http://0177.0.0.1",
            "http://192.168.01.5", "http://10.0.0.01",
            "http://user@evil.example", "http://user:pw@192.168.1.5", "http://192.168.1.5.evil.example",
            "http://192.168.1.5.local", "http://evil.example", "http://seerr", "http://localhost.evil.example",
            "http://8.8.8.8", "http://169.254.1.1", "http://172.32.0.1", "http://[2001:db8::1]", "http://[::ffff:8.8.8.8]",
            "ftp://192.168.1.5"
        ]
        for text in refused {
            XCTAssertFalse(SeerrSession.acceptsServerSetAddress(try XCTUnwrap(URL(string: text))), text)
        }
        let accepted = [
            "http://192.168.1.5:5055", "http://10.0.0.2", "http://172.16.4.4", "http://127.0.0.1:5055",
            "http://[::1]:5055", "http://[fd12::5]", "http://[fe80::1]", "http://seerr.local:5055",
            "https://requests.example.com", "https://2130706433"
        ]
        for text in accepted {
            XCTAssertTrue(SeerrSession.acceptsServerSetAddress(try XCTUnwrap(URL(string: text))), text)
        }
    }

    /// The server sets a new address while a sign-in is in flight: the
    /// session that comes back belongs to the old address and is dropped, not
    /// saved as the new one's.
    func testASignInThatLandsAfterTheAddressChangedIsDropped() async throws {
        stubSignIns()
        SeerrStubServer.delays["POST /api/v1/auth/local"] = 0.3
        let session = session()
        await session.setServerManagedAddress(SeerrFixtures.server)
        session.confirmServerAddress(SeerrFixtures.server)

        let signIn = Task { await session.signInLocal(email: "mom@example.com", password: "pw") }
        while SeerrStubServer.requests("POST", "/api/v1/auth/local").isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        let other = try XCTUnwrap(URL(string: "https://other.example.com"))
        await session.setServerManagedAddress(other)
        await signIn.value

        XCTAssertEqual(session.serverURL, other)
        XCTAssertFalse(session.isActive)
        XCTAssertNil(credentials.cookie(forKey: SeerrSession.cookieKey(for: other)), "no session saved for the new address")
        XCTAssertNil(credentials.cookie(forKey: SeerrSession.cookieKey(for: SeerrFixtures.server)))
    }

    func testAnAddressTheViewerTypedNeedsNoQuestion() async {
        stubSignIns()
        let session = session()
        _ = session.setServerAddress(SeerrFixtures.server.absoluteString)

        XCTAssertFalse(session.needsAddressConfirmation)
        await session.signInLocal(email: "mom@example.com", password: "pw")

        XCTAssertTrue(session.isActive)
    }

    func testTheYesIsRememberedPerAddress() async throws {
        let first = session()
        await first.setServerManagedAddress(SeerrFixtures.server)
        first.confirmServerAddress(SeerrFixtures.server)

        let relaunched = session()
        XCTAssertTrue(relaunched.isServerAddressManaged)
        XCTAssertFalse(relaunched.needsAddressConfirmation)

        await relaunched.setServerManagedAddress(try XCTUnwrap(URL(string: "https://other.example.com")))
        XCTAssertTrue(relaunched.needsAddressConfirmation, "a different address asks again")
    }

    /// When no Jellyfin server is left to set it, an address the viewer never
    /// agreed to must not become "their own" and skip the question.
    func testAnUnconfirmedAddressIsDroppedNotAdoptedWhenReleased() async {
        let session = session()
        await session.setServerManagedAddress(SeerrFixtures.server)

        session.releaseManagedAddress()

        XCTAssertFalse(session.isServerAddressManaged)
        XCTAssertNil(session.serverURL)
        XCTAssertNil(defaults.string(forKey: "seerr.serverURL"))
    }

    func testAConfirmedAddressBecomesTheViewersOwnWhenReleased() async {
        let session = session()
        await session.setServerManagedAddress(SeerrFixtures.server)
        session.confirmServerAddress(SeerrFixtures.server)

        session.releaseManagedAddress()

        XCTAssertEqual(session.serverURL, SeerrFixtures.server)
        XCTAssertEqual(defaults.string(forKey: "seerr.serverURL"), SeerrFixtures.server.absoluteString)
        XCTAssertFalse(session.needsAddressConfirmation)
    }

    func testTheQuestionNamesTheHostAndPort() throws {
        XCTAssertEqual(SeerrAddressText.displayHost(try XCTUnwrap(URL(string: "https://requests.example.com:8443/x"))),
                       "requests.example.com:8443")
        XCTAssertEqual(SeerrAddressText.displayHost(SeerrFixtures.server), "seerr.test")
    }
}
