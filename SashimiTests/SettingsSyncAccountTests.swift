import XCTest
@testable import Sashimi

/// Two people on one device (#1258): each one's changes go to their own
/// account only, and each finds their own choices on coming back. Through the
/// production service, client and tvOS adapters, with the network, the clock,
/// the UserDefaults suite and who is signed in replaced.
@MainActor
final class SettingsSyncAccountTests: XCTestCase {
    private let getRoute = "GET /DisplayPreferences/sashimi-settings"
    private let postRoute = "POST /DisplayPreferences/sashimi-settings"
    private let path = "/DisplayPreferences/sashimi-settings"
    private let ann = SettingsSyncAccount(serverID: "entry-a", userID: "ann")
    private let ben = SettingsSyncAccount(serverID: "entry-b", userID: "ben")
    private let rows: [HomeRowConfig] = [
        .builtIn(.hero), .builtIn(.continueWatching), .builtIn(.channels),
        .library(id: "a", name: "A"), .library(id: "b", name: "B"), .builtIn(.requests),
    ]
    private var suiteName = ""
    private var defaults = UserDefaults.standard
    private var clock: Int64 = 5_000
    private var active: SettingsSyncAccount?
    private var saved: [SettingsSyncAccount] = []
    private var isPlex = false
    private var clients: [String: JellyfinClient] = [:]
    private var run = ""
    private var home = HomeScreenSettings(defaults: UserDefaults())
    private var menu = SideMenuSettings(defaults: UserDefaults())

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        suiteName = "SettingsSyncAccountTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName) ?? .standard
        clock = 5_000
        run = UUID().uuidString.lowercased()
        clients = [:]
        active = ann
        saved = [ann, ben]
        isPlex = false
        home = HomeScreenSettings(defaults: defaults)
        menu = SideMenuSettings(defaults: defaults)
        store([:])
        JellyfinRouteStub.routes[postRoute] = (204, "")
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    // MARK: Fixture

    private func host(_ account: SettingsSyncAccount) -> String { "\(account.userID)-\(run).local" }

    private func client() -> JellyfinClient? {
        guard let active else { return nil }
        if let client = clients[active.key] { return client }
        guard let url = URL(string: "http://\(host(active))") else { return nil }
        let client = JellyfinClient(serverURL: url, accessToken: "token", userId: active.userID)
        clients[active.key] = client
        return client
    }

    private func service(pushDelay: Duration = .zero, layouts: Bool = false) -> SettingsSyncService {
        let sync = SettingsSyncService(
            defaults: defaults, client: { [unowned self] in client() }, now: { [unowned self] in clock },
            pushDelay: pushDelay, capabilities: { [unowned self] in isPlex ? .plex : .jellyfin },
            account: { [unowned self] in active }, savedAccounts: { [unowned self] in saved })
        if layouts {
            sync.layoutSource = HomeRowsSettingsSync(settings: home)
            sync.sideMenuSource = SideMenuSettingsSync(settings: home, menu: menu)
        }
        sync.start()
        return sync
    }

    /// What the server answers whoever asks next.
    private func store(_ prefs: [String: String]) {
        let object: [String: Any] = ["Id": "sashimi-settings", "Client": "sashimi", "CustomPrefs": prefs]
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        JellyfinRouteStub.routes[getRoute] = (200, String(bytes: data, encoding: .utf8) ?? "")
    }

    private func posted(to account: SettingsSyncAccount) -> [[String: String]] {
        JellyfinRouteStub.requests("POST", path, host: host(account)).map { SettingsSync.customPrefs(in: $0.body) }
    }

    private func change(_ value: Any, _ key: String, at time: Int64, _ sync: SettingsSyncService) {
        clock = time
        defaults.set(value, forKey: key)
        sync.noteLocalChanges()
    }

    /// `SessionManager` saves the active server as it changes, which posts a
    /// defaults change at once.
    private func switchTo(_ account: SettingsSyncAccount, _ sync: SettingsSyncService) {
        active = account
        defaults.set(account.serverID, forKey: "activeServerId")
        sync.noteLocalChanges()
    }

    /// The account changes, then its session's reconcile runs.
    private func signIn(_ account: SettingsSyncAccount, _ sync: SettingsSyncService) async {
        switchTo(account, sync)
        await sync.reconcile()
        await sync.waitForPendingWork()
    }

    private func waitForRequest(_ method: String, to account: SettingsSyncAccount) async {
        for _ in 0..<200 where JellyfinRouteStub.requests(method, path, host: host(account)).isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(JellyfinRouteStub.requests(method, path, host: host(account)).isEmpty, "\(method) never sent")
    }

    // MARK: Switching

    /// What happened on an Apple TV: subtitles turned on in the player by one
    /// person came on for the next one, on every device of theirs.
    func testAChangeIsNotWrittenToTheNextAccount() async {
        let sync = service()
        change(true, "subtitlesEnabled", at: 9_000, sync)
        await sync.waitForPendingWork()
        XCTAssertEqual(posted(to: ann).last?["subtitlesEnabled"], #"{"t":9000,"v":true}"#)

        store(["subtitlesEnabled": #"{"v":false,"t":100}"#])
        await signIn(ben, sync)
        XCTAssertEqual(posted(to: ben), [])
        XCTAssertFalse(defaults.bool(forKey: "subtitlesEnabled"), "ben's own choice")

        store(["subtitlesEnabled": #"{"v":true,"t":9000}"#])
        await signIn(ann, sync)
        XCTAssertTrue(defaults.bool(forKey: "subtitlesEnabled"), "ann's again")
        XCTAssertEqual(posted(to: ann).count, 1, "nothing new to write")
    }

    /// Nothing stored: the app's defaults, as on a device of ben's own.
    func testASettingTheNextAccountNeverStoredShowsTheDefaultAndIsNotWritten() async {
        let sync = service()
        change(true, "subtitlesEnabled", at: 9_000, sync)
        change(120, "resumeThresholdSeconds", at: 9_001, sync)
        await sync.waitForPendingWork()

        await signIn(ben, sync)
        XCTAssertEqual(posted(to: ben), [])
        XCTAssertNil(defaults.object(forKey: "subtitlesEnabled"))
        XCTAssertNil(defaults.object(forKey: "resumeThresholdSeconds"))

        change(10, "resumeThresholdSeconds", at: 9_500, sync)
        await sync.waitForPendingWork()
        XCTAssertEqual(posted(to: ben).last?["resumeThresholdSeconds"], #"{"t":9500,"v":10}"#)
        XCTAssertNil(posted(to: ben).last?["subtitlesEnabled"])
    }

    func testAChangeMadeOfflineIsKeptForItsAccount() async {
        let sync = service()
        JellyfinRouteStub.transportFailures = [getRoute]
        change(true, "autoSkipIntro", at: 9_000, sync)
        await sync.waitForPendingWork()
        JellyfinRouteStub.transportFailures = []

        await signIn(ben, sync)
        XCTAssertEqual(posted(to: ben), [])
        XCTAssertFalse(defaults.bool(forKey: "autoSkipIntro"))

        clock = 20_000
        store(["autoSkipIntro": #"{"v":false,"t":100}"#])
        await signIn(ann, sync)
        XCTAssertTrue(defaults.bool(forKey: "autoSkipIntro"))
        XCTAssertEqual(posted(to: ann).last?["autoSkipIntro"], #"{"t":9000,"v":true}"#, "with the time it was made")
    }

    /// Picked in the player for one video: "Use for All Videos" would have
    /// saved it as the next person's default.
    func testAViewModePickedInThePlayerIsNotTheNextAccounts() async {
        let store = VideoViewModeStore.shared
        defer { store.startOver() }
        let sync = service()
        store.choose(.zoom)
        self.store(["defaultViewMode": #"{"v":"stretch","t":7000}"#])
        await sync.reconcile()
        XCTAssertEqual(store.sessionMode, .zoom, "another device's change leaves it")
        switchTo(ben, sync)
        XCTAssertNil(store.sessionMode)
        await sync.waitForPendingWork()
    }

    // MARK: Work under way

    func testAPushStillWaitingAtTheSwitchDoesNotGoToTheNextAccount() async {
        let sync = service(pushDelay: .milliseconds(80))
        change(true, "subtitlesEnabled", at: 9_000, sync)
        switchTo(ben, sync)
        try? await Task.sleep(for: .milliseconds(200))
        await sync.waitForPendingWork()
        await signIn(ben, sync)
        XCTAssertEqual(posted(to: ben), [])

        await signIn(ann, sync)
        XCTAssertEqual(posted(to: ann).last?["subtitlesEnabled"], #"{"t":9000,"v":true}"#)
    }

    /// The answer for ann arrives when ben is already here.
    func testAReadUnderWayAtTheSwitchIsDropped() async {
        let sync = service()
        await sync.waitForPendingWork()
        store(["subtitlesEnabled": #"{"v":true,"t":7000}"#])
        JellyfinRouteStub.delays[getRoute] = 0.3
        change(true, "autoSkipIntro", at: 9_000, sync)
        await waitForRequest("GET", to: ann)
        switchTo(ben, sync)
        await sync.waitForPendingWork()

        XCTAssertFalse(defaults.bool(forKey: "subtitlesEnabled"), "ann's stored choice is not applied to ben")
        XCTAssertNil(sync.stamps["subtitlesEnabled"])
        XCTAssertEqual(posted(to: ben), [])
        XCTAssertEqual(posted(to: ann), [])

        JellyfinRouteStub.delays = [:]
        await signIn(ann, sync)
        XCTAssertEqual(posted(to: ann).last?["autoSkipIntro"], #"{"t":9000,"v":true}"#, "still sent later")
    }

    func testAWriteUnderWayAtTheSwitchGoesToItsOwnAccount() async {
        let sync = service()
        await sync.waitForPendingWork()
        JellyfinRouteStub.delays[postRoute] = 0.3
        change(true, "subtitlesEnabled", at: 9_000, sync)
        await waitForRequest("POST", to: ann)
        await signIn(ben, sync)

        XCTAssertEqual(posted(to: ann).map { $0["subtitlesEnabled"] }, [#"{"t":9000,"v":true}"#])
        XCTAssertEqual(posted(to: ben), [])
        XCTAssertFalse(defaults.bool(forKey: "subtitlesEnabled"))
    }

    // MARK: Home rows and side menu

    func testRowsAndSideMenuStayWithTheirAccount() async {
        home.rowConfigs = rows
        home.saveSettings()
        let sync = service(layouts: true)
        clock = 9_000
        home.toggleVisibility(for: rows[4])
        menu.setShown(false, for: .lists)
        sync.layoutChanged()
        sync.sideMenuChanged()
        await sync.waitForPendingWork()
        XCTAssertNotNil(posted(to: ann).last?["homeRows"])
        XCTAssertNotNil(posted(to: ann).last?["sideMenu"])

        await signIn(ben, sync)
        XCTAssertEqual(menu.hidden, [])
        // Home loads ben's libraries, the same ones.
        clock = 9_500
        home.updateWithLibraries(["a", "b"].map { JellyfinLibrary(id: $0, name: $0.uppercased(), collectionType: nil, imageTags: nil) })
        sync.layoutChanged()
        sync.sideMenuChanged()
        await sync.waitForPendingWork()
        XCTAssertEqual(home.rowConfigs.map(\.isVisible), [Bool](repeating: true, count: 6))
        XCTAssertEqual(posted(to: ben), [])

        await signIn(ann, sync)
        XCTAssertEqual(home.rowConfigs.first { $0.id == "library_b" }?.isVisible, false)
        XCTAssertEqual(menu.hidden, [.lists])
        sync.layoutChanged()
        sync.sideMenuChanged()
        XCTAssertEqual(sync.stamps["homeRows"], 9_000, "coming back is not an edit")
        XCTAssertEqual(sync.stamps["sideMenu"], 9_000)
    }

    // MARK: Upgrades

    /// An install from before: ann's choices and stamps, ben active.
    private func upgradedInstall() {
        defaults.set(true, forKey: "subtitlesEnabled")
        defaults.set(120, forKey: "resumeThresholdSeconds")
        defaults.set(["subtitlesEnabled": 9_000, "resumeThresholdSeconds": 1], forKey: SettingsSyncService.stampsKey)
        defaults.set(["subtitlesEnabled": #"{"v":true}"#, "resumeThresholdSeconds": #"{"v":120}"#], forKey: SettingsSyncService.snapshotKey)
        active = ben
    }

    func testAnUpgradedInstallKeepsItsSettingsAndWritesNone() async {
        upgradedInstall()
        store(["subtitlesEnabled": #"{"v":false,"t":100}"#, "resumeThresholdSeconds": #"{"v":60,"t":1}"#])
        let sync = service()
        await signIn(ben, sync)
        XCTAssertEqual(posted(to: ben), [])
        XCTAssertFalse(defaults.bool(forKey: "subtitlesEnabled"), "what ben's account says wins")
        XCTAssertEqual(defaults.integer(forKey: "resumeThresholdSeconds"), 120, "never a choice made on a date: as it was")

        store([:])
        await signIn(ann, sync)
        XCTAssertEqual(posted(to: ann), [])
        XCTAssertTrue(defaults.bool(forKey: "subtitlesEnabled"), "as the device was, for an account it had then")

        change(60, "resumeThresholdSeconds", at: 9_900, sync)
        await sync.waitForPendingWork()
        XCTAssertEqual(posted(to: ann).last?["resumeThresholdSeconds"], #"{"t":9900,"v":60}"#)
        XCTAssertNil(posted(to: ann).last?["subtitlesEnabled"])
    }

    func testAnUpgradedInstallsRowsAreKeptAndNotWritten() async {
        home.rowConfigs = rows
        home.rowConfigs[4].isVisible = false
        home.saveSettings()
        menu.setShown(false, for: .lists)
        active = nil
        let sync = service(layouts: true)
        await signIn(ben, sync)
        XCTAssertEqual(home.rowConfigs[4].isVisible, false)
        XCTAssertEqual(menu.hidden, [.lists])
        XCTAssertEqual(posted(to: ben), [])
    }

    /// Each device had seeded its own value at 1, so the entry this one had
    /// always passed over must not turn Skip Intro off at the upgrade.
    func testAnUpgradeChangesNothingForAPersonWhoNeverSharedTheDevice() async {
        home.rowConfigs = rows
        home.rowConfigs[4].isVisible = false
        home.saveSettings()
        menu.setShown(false, for: .lists)
        defaults.set(true, forKey: "autoSkipIntro")
        defaults.set(120, forKey: "resumeThresholdSeconds")
        defaults.set(["autoSkipIntro": 1, "resumeThresholdSeconds": 9_000, "homeRows": 1, "sideMenu": 7_000], forKey: SettingsSyncService.stampsKey)
        saved = [ann]
        let otherRows = #"[{"id":"library:b","on":true},{"id":"hero","on":false}]"#
        let otherMenu = #"[{"id":"lists","menu":true},{"id":"watchlist","menu":false}]"#
        store(["autoSkipIntro": #"{"v":false,"t":1}"#, "resumeThresholdSeconds": #"{"v":60,"t":8000}"#,
               "homeRows": #"{"v":\#(otherRows),"t":1}"#, "sideMenu": #"{"v":\#(otherMenu),"t":7000}"#])
        let before = home.rowConfigs
        let sync = service(layouts: true)
        await signIn(ann, sync)
        XCTAssertTrue(defaults.bool(forKey: "autoSkipIntro"))
        XCTAssertEqual(defaults.integer(forKey: "resumeThresholdSeconds"), 120)
        XCTAssertEqual(home.rowConfigs, before)
        XCTAssertEqual(menu.hidden, [.lists])
        XCTAssertEqual(posted(to: ann), [], "what was seen is no reason to write")

        // A change made elsewhere since then still arrives.
        store(["autoSkipIntro": #"{"v":false,"t":9500}"#, "homeRows": #"{"v":\#(otherRows),"t":9500}"#, "sideMenu": #"{"v":\#(otherMenu),"t":9500}"#])
        await signIn(ann, sync)
        XCTAssertFalse(defaults.bool(forKey: "autoSkipIntro"))
        XCTAssertEqual(home.rowConfigs.first { $0.id == "hero" }?.isVisible, false)
        XCTAssertEqual(menu.hidden, [.watchlist])
        XCTAssertEqual(posted(to: ann), [])
    }

    /// Straight from a version before sync: no stamps to go by.
    func testAnUpgradeFromBeforeSyncKeepsWhatWasSet() async {
        defaults.set(true, forKey: "autoSkipIntro")
        saved = [ann]
        store(["autoSkipIntro": #"{"v":false,"t":1}"#, "showQualityBadges": #"{"v":false,"t":1}"#])
        let sync = service()
        await signIn(ann, sync)
        XCTAssertTrue(defaults.bool(forKey: "autoSkipIntro"))
        XCTAssertEqual(defaults.object(forKey: "showQualityBadges") as? Bool, false, "never set here")
        XCTAssertEqual(posted(to: ann), [])
    }

    /// iPhone, iPad and Mac kept the rows per server entry, so whose those
    /// were is known with several accounts too.
    func testWhatWasSeenPerServerStaysWithItsAccount() {
        defaults.set(["homeRows.entry-a": 700, "homeRows.entry-b": 800, "autoSkipIntro": 900], forKey: SettingsSyncService.stampsKey)
        let accounts = SettingsSyncAccounts(defaults: defaults)
        let keys: (String) -> [String: [String]] = { ["homeRows.\($0)": ["rows.\($0)"], "autoSkipIntro": ["autoSkipIntro"]] }
        XCTAssertFalse(accounts.enter(ann, saved: saved, settingKeys: keys))
        XCTAssertEqual(defaults.dictionary(forKey: SettingsSyncService.seenKey) as? [String: Int], ["homeRows.entry-a": 700])
        XCTAssertTrue(accounts.enter(ben, saved: saved, settingKeys: keys))
        XCTAssertEqual(defaults.dictionary(forKey: SettingsSyncService.seenKey) as? [String: Int], ["homeRows.entry-b": 800])
        XCTAssertNil(defaults.object(forKey: SettingsSyncService.stampsKey))
    }

    /// Killed while ben's settings were replacing ann's.
    func testASwitchCutShortIsFinishedAtTheNextLaunch() async {
        var sync = service()
        change(true, "subtitlesEnabled", at: 9_000, sync)
        await sync.waitForPendingWork()
        await signIn(ben, sync)
        defaults.set(ann.key, forKey: SettingsSyncAccounts.enteringKey)
        defaults.set(300, forKey: "resumeThresholdSeconds")
        active = nil

        sync = service()
        await signIn(ann, sync)
        XCTAssertTrue(defaults.bool(forKey: "subtitlesEnabled"))
        XCTAssertNil(defaults.object(forKey: "resumeThresholdSeconds"), "the half-way mix is nobody's")
        XCTAssertNil(posted(to: ann).last?["resumeThresholdSeconds"])
    }

    // MARK: Sessions

    /// Signing out removes the server entry; signing in makes a new one.
    func testSigningOutAndInAgainKeepsTheSettings() async {
        let sync = service()
        JellyfinRouteStub.transportFailures = [getRoute]
        change(true, "autoSkipIntro", at: 9_000, sync)
        await sync.waitForPendingWork()
        JellyfinRouteStub.transportFailures = []
        active = nil
        let again = SettingsSyncAccount(serverID: "entry-a2", userID: "ann")
        saved = [ben, again]
        await signIn(again, sync)
        XCTAssertTrue(defaults.bool(forKey: "autoSkipIntro"))
        XCTAssertEqual(posted(to: again).last?["autoSkipIntro"], #"{"t":9000,"v":true}"#)
    }

    /// Editing a server can sign its entry in as someone else.
    func testAnotherUserOnTheSameServerEntryIsAnotherAccount() async {
        let sync = service()
        change(true, "subtitlesEnabled", at: 9_000, sync)
        await sync.waitForPendingWork()
        let other = SettingsSyncAccount(serverID: ann.serverID, userID: "cat")
        saved = [other, ben]
        await signIn(other, sync)
        XCTAssertEqual(posted(to: other), [])
        XCTAssertFalse(defaults.bool(forKey: "subtitlesEnabled"))
    }

    func testChangesMadeOnPlexStayThere() async {
        let sync = service()
        await sync.waitForPendingWork()
        isPlex = true
        switchTo(ben, sync)
        change(true, "subtitlesEnabled", at: 9_000, sync)
        await sync.waitForPendingWork()
        XCTAssertTrue(JellyfinRouteStub.requests(host: host(ben)).isEmpty)

        isPlex = false
        await signIn(ann, sync)
        XCTAssertEqual(posted(to: ann), [])
        XCTAssertFalse(defaults.bool(forKey: "subtitlesEnabled"))
    }

    func testWithSyncOffChangesStillBelongToTheirAccount() async {
        let sync = service()
        sync.isEnabled = false
        sync.noteLocalChanges()
        await sync.waitForPendingWork()
        JellyfinRouteStub.recorded = []
        change(true, "subtitlesEnabled", at: 9_000, sync)
        await signIn(ben, sync)
        change(true, "autoSkipIntro", at: 9_100, sync)
        await sync.waitForPendingWork()
        XCTAssertTrue(JellyfinRouteStub.requests(host: host(ann)).isEmpty)
        XCTAssertTrue(JellyfinRouteStub.requests(host: host(ben)).isEmpty)

        sync.isEnabled = true
        sync.noteLocalChanges()
        await sync.reconcile()
        XCTAssertEqual(posted(to: ben).last?["autoSkipIntro"], #"{"t":9100,"v":true}"#)
        XCTAssertNil(posted(to: ben).last?["subtitlesEnabled"])
        XCTAssertEqual(posted(to: ann), [])
    }
}
