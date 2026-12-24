import Security
import XCTest
@testable import Sashimi

/// Older builds mirrored the active Jellyfin server's token into one unscoped
/// Keychain slot ("accessToken") and read it back as a fallback. The slot is
/// gone (#1063): launch moves an old install's token to its server's scoped
/// key once and deletes the slot, and nothing writes it again.
@MainActor
final class LegacyTokenSlotMigrationTests: XCTestCase {
    private let defaultKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName",
                               "legacyAccessTokenServerID", "accessToken"]
    private var savedDefaults: [String: Any] = [:]
    private var savedSlot: String?
    private var scopedKeys: [String] = []

    override func setUp() {
        super.setUp()
        for key in defaultKeys {
            if let value = UserDefaults.standard.object(forKey: key) { savedDefaults[key] = value }
            UserDefaults.standard.removeObject(forKey: key)
        }
        savedSlot = KeychainHelper.get(forKey: "accessToken")
        _ = KeychainHelper.delete(forKey: "accessToken")
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        JellyfinRouteStub.routes["GET /Playback/BitrateTest"] = (200, String(repeating: "0", count: 1_100_000))
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        for key in defaultKeys {
            if let value = savedDefaults[key] {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        if let savedSlot {
            _ = KeychainHelper.save(savedSlot, forKey: "accessToken")
        } else {
            _ = KeychainHelper.delete(forKey: "accessToken")
        }
        for key in scopedKeys { _ = KeychainHelper.delete(forKey: key) }
        super.tearDown()
    }

    private func server(_ id: String, url: String = "https://slot.example:8920") -> ServerConfig {
        ServerConfig(id: id, name: id, url: URL(string: url) ?? URL(fileURLWithPath: "/"),
                     username: "tester", userId: "user-\(id)")
    }

    private func manager(_ servers: [ServerConfig], active: String?) -> SessionManager {
        for saved in servers { scopedKeys.append("accessToken.\(saved.id)") }
        return SessionManager(restoreOnLaunch: false, initialServers: servers,
                              initialActiveServerId: active, initialDefaultServerId: servers.first?.id)
    }

    private func fillSlot(_ token: String, owner: String?) {
        XCTAssertTrue(KeychainHelper.save(token, forKey: "accessToken"))
        UserDefaults.standard.set(owner, forKey: "legacyAccessTokenServerID")
    }

    private func assertSlotGone(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(KeychainHelper.get(forKey: "accessToken"), "the legacy slot is still there", file: file, line: line)
        XCTAssertNil(UserDefaults.standard.string(forKey: "legacyAccessTokenServerID"), file: file, line: line)
    }

    // MARK: - Launch

    /// An install that last ran an old build: the active server's token only
    /// in the slot. Launch signs in with it, keeps it under the server's own
    /// key, and leaves no unscoped copy behind.
    func testLaunchMovesTheSlotTokenToItsServerAndDeletesTheSlot() async {
        let saved = server("slot-launch")
        scopedKeys.append("accessToken.\(saved.id)")
        UserDefaults.standard.set(try? JSONEncoder().encode([saved]), forKey: "servers")
        UserDefaults.standard.set(saved.id, forKey: "activeServerId")
        UserDefaults.standard.set(saved.id, forKey: "defaultServerId")
        fillSlot("slot-token", owner: saved.id)

        let manager = SessionManager(restoreOnLaunch: false)
        await manager.restoreSession()
        BandwidthMeasurementStore.shared.clearMeasurement(for: saved.url)

        XCTAssertTrue(manager.isAuthenticated)
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(saved.id)"), "slot-token")
        assertSlotGone()
    }

    /// Signing in to a Jellyfin server never writes the unscoped slot.
    func testActivatingAJellyfinServerNeverWritesTheSlot() async {
        let saved = server("slot-activate")
        _ = KeychainHelper.save("scoped-token", forKey: "accessToken.\(saved.id)")
        let manager = manager([saved], active: nil)

        await manager.switchServer(to: saved.id)
        BandwidthMeasurementStore.shared.clearMeasurement(for: saved.url)

        XCTAssertEqual(manager.activeServerId, saved.id)
        assertSlotGone()
    }

    // MARK: - The migration step

    func testAMarkedOwnerGetsTheTokenEvenWhenAnotherServerIsActive() {
        let owner = server("slot-owner")
        let other = server("slot-other", url: "https://other.example")
        _ = KeychainHelper.save("other-token", forKey: "accessToken.\(other.id)")
        fillSlot("owner-token", owner: owner.id)

        manager([owner, other], active: other.id).migrateLegacyTokenSlot()

        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(owner.id)"), "owner-token")
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(other.id)"), "other-token")
        assertSlotGone()
    }

    func testAScopedTokenAlreadyThereWins() {
        let saved = server("slot-scoped")
        _ = KeychainHelper.save("current-token", forKey: "accessToken.\(saved.id)")
        fillSlot("stale-copy", owner: saved.id)

        manager([saved], active: saved.id).migrateLegacyTokenSlot()

        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(saved.id)"), "current-token")
        assertSlotGone()
    }

    /// The server's own item has a token issued for another address: the slot
    /// is older than that, so it doesn't take its place.
    func testATokenForAnotherAddressAlreadyThereStays() {
        let saved = server("slot-moved")
        XCTAssertTrue(ServerToken.save("moved-token", for: server("slot-moved", url: "https://moved.example")))
        fillSlot("stale-copy", owner: saved.id)

        let manager = manager([saved], active: saved.id)
        manager.migrateLegacyTokenSlot()

        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(saved.id)"), "moved-token")
        XCTAssertNil(manager.token(for: saved), "it isn't this address's")
        assertSlotGone()
    }

    /// Before the owner marker: one saved server whose address and user agree
    /// with the old single-server keys is the slot's owner.
    func testAnUnmarkedSlotMovesToTheMatchingOnlyServer() {
        let saved = server("slot-unmarked")
        UserDefaults.standard.set("https://slot.example:8920", forKey: "serverURL")
        UserDefaults.standard.set(saved.userId, forKey: "userId")
        fillSlot("unmarked-token", owner: nil)

        manager([saved], active: saved.id).migrateLegacyTokenSlot()

        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(saved.id)"), "unmarked-token")
        assertSlotGone()
    }

    /// With several servers and no marker the slot could be anyone's: it is
    /// dropped without being given to any of them, as the old fallback never
    /// used it either.
    func testAnUnmarkedSlotWithSeveralServersGoesToNobody() {
        let first = server("slot-first")
        let second = server("slot-second", url: "https://second.example")
        UserDefaults.standard.set("https://slot.example:8920", forKey: "serverURL")
        UserDefaults.standard.set(first.userId, forKey: "userId")
        fillSlot("anyones-token", owner: nil)

        manager([first, second], active: first.id).migrateLegacyTokenSlot()

        XCTAssertNil(KeychainHelper.get(forKey: "accessToken.\(first.id)"))
        XCTAssertNil(KeychainHelper.get(forKey: "accessToken.\(second.id)"))
        assertSlotGone()
    }

    func testAPlexOwnerNeverGetsTheSlotToken() {
        let plex = ServerConfig(
            id: "slot-plex", name: "plex", url: URL(string: "https://plex.example:32400") ?? URL(fileURLWithPath: "/"),
            username: "owner", userId: "account", kind: .plex,
            plex: PlexServerInfo(machineIdentifier: "m", accountUUID: "a", isOwned: true, sourceTitle: nil,
                                 connections: [], lastGoodURI: nil)
        )
        fillSlot("jellyfin-token", owner: plex.id)

        manager([plex], active: plex.id).migrateLegacyTokenSlot()

        XCTAssertNil(KeychainHelper.get(forKey: "accessToken.\(plex.id)"))
        assertSlotGone()
    }

    /// No saved servers yet: the pre multi-server migration may still need
    /// the slot, so it is left alone.
    func testWithNoSavedServersTheSlotIsLeftForTheSessionMigration() {
        fillSlot("pre-multi-server-token", owner: nil)

        manager([], active: nil).migrateLegacyTokenSlot()

        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken"), "pre-multi-server-token")
    }

    /// A plaintext copy from pre-Keychain builds is never read once servers
    /// exist, so it does not stay on disk.
    func testAPlaintextCopyIsScrubbedOnceServersExist() {
        let saved = server("slot-plaintext")
        UserDefaults.standard.set("plaintext-token", forKey: "accessToken")

        manager([saved], active: saved.id).migrateLegacyTokenSlot()

        XCTAssertNil(UserDefaults.standard.string(forKey: "accessToken"))
    }

    // MARK: - Failures keep the token

    /// A Keychain that answers for some keys and fails the rest.
    private func keychain(
        unavailable: Set<String> = [],
        failSave: Bool = false,
        failDelete: Bool = false
    ) -> SessionManager.LegacySlotKeychain {
        var live = SessionManager.LegacySlotKeychain.live
        let liveLookup = live.lookup
        live.lookup = { key in unavailable.contains(key) ? .unavailable(errSecInteractionNotAllowed) : liveLookup(key) }
        let liveToken = live.lookupToken
        live.lookupToken = { unavailable.contains("accessToken.\($0.id)") ? .unavailable : liveToken($0) }
        if failSave { live.save = { _, _ in false } }
        if failDelete { live.delete = { _ in false } }
        return live
    }

    /// Before first unlock the Keychain cannot answer: that is not "no
    /// token", so the marker and the slot stay for the next launch.
    func testAnUnreadableSlotChangesNothing() {
        let saved = server("slot-locked")
        fillSlot("locked-token", owner: saved.id)

        manager([saved], active: saved.id).migrateLegacyTokenSlot(keychain: keychain(unavailable: ["accessToken"]))

        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken"), "locked-token")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "legacyAccessTokenServerID"), saved.id,
                       "the owner marker went while the slot could not be read")
        XCTAssertNil(KeychainHelper.get(forKey: "accessToken.\(saved.id)"))
    }

    /// The owner's own key could not be read: overwriting or deleting would
    /// be a guess, so nothing changes.
    func testAnUnreadableScopedKeyChangesNothing() {
        let saved = server("slot-scoped-locked")
        fillSlot("slot-token", owner: saved.id)

        manager([saved], active: saved.id)
            .migrateLegacyTokenSlot(keychain: keychain(unavailable: ["accessToken.\(saved.id)"]))

        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken"), "slot-token", "the slot went with its token unmoved")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "legacyAccessTokenServerID"), saved.id)
    }

    /// The scoped save fails: the slot stays, and the next launch moves it.
    func testAFailedSaveKeepsTheSlotAndTheNextLaunchMovesIt() {
        let saved = server("slot-save-fails")
        fillSlot("retry-token", owner: saved.id)
        let manager = manager([saved], active: saved.id)

        manager.migrateLegacyTokenSlot(keychain: keychain(failSave: true))

        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken"), "retry-token")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "legacyAccessTokenServerID"), saved.id)
        XCTAssertNil(KeychainHelper.get(forKey: "accessToken.\(saved.id)"))

        manager.migrateLegacyTokenSlot()

        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(saved.id)"), "retry-token")
        assertSlotGone()
    }

    /// The slot could not be deleted: its marker stays with it, so the next
    /// launch still knows whose it is.
    func testAFailedDeleteKeepsTheMarker() {
        let saved = server("slot-delete-fails")
        fillSlot("kept-token", owner: saved.id)

        manager([saved], active: saved.id).migrateLegacyTokenSlot(keychain: keychain(failDelete: true))

        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(saved.id)"), "kept-token")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "legacyAccessTokenServerID"), saved.id,
                       "the marker went though the slot is still there")
    }

    /// Signing out deletes a slot an old build left behind; with the
    /// serverURL/userId mirror still written it would otherwise let the pre
    /// multi-server migration sign the user back in at the next launch.
    func testSigningOutDeletesALeftoverSlot() async {
        let saved = server("slot-signout")
        _ = KeychainHelper.save("scoped-token", forKey: "accessToken.\(saved.id)")
        let manager = manager([saved], active: saved.id)
        fillSlot("leftover-token", owner: saved.id)

        manager.logout(reason: .userInitiated)
        await manager.pendingTeardown?.value

        XCTAssertNil(KeychainHelper.get(forKey: "accessToken"))
    }

    /// A slot skipped at a locked-Keychain launch, owned by another saved
    /// server: signing out of the active one moves it to its owner before
    /// deleting it, so that server stays signed in.
    func testSigningOutMovesALeftoverSlotToItsOwnerFirst() async {
        let active = server("slot-signout-active")
        let owner = server("slot-signout-owner", url: "https://owner.example")
        _ = KeychainHelper.save("active-token", forKey: "accessToken.\(active.id)")
        let manager = manager([active, owner], active: active.id)
        fillSlot("owner-token", owner: owner.id)

        manager.logout(reason: .userInitiated)
        await manager.pendingTeardown?.value

        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(owner.id)"), "owner-token",
                       "the slot was deleted before its token reached its server")
        assertSlotGone()
    }
}
