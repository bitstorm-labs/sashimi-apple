import Combine
import Foundation
import os
import UIKit

private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "SettingsSync")

/// A device's Home row layout, in shared ids. Each app target supplies one
/// (tvOS `HomeScreenSettings`, iPhone/iPad/Mac `HomeRowSettings`).
@MainActor
protocol SettingsSyncLayoutSource: AnyObject {
    /// Where this layout's stamp is kept. Per server where the rows are.
    var stampKey: String { get }
    func stampKey(serverID: String) -> String
    /// The UserDefaults keys that hold it for a saved server entry.
    func settingKeys(serverID: String) -> [String]
    /// Those keys were replaced (another account): read them again.
    func reload()
    /// The rows now, in order; nil while the device doesn't know them yet.
    func currentLayout() -> [SettingsSync.LayoutEntry]?
    /// Reorders and switches this device's rows to `layout` and saves them.
    func apply(_ layout: [SettingsSync.LayoutEntry])
    /// Fires after the rows change (delivered later on the main queue).
    var changes: AnyPublisher<Void, Never> { get }
}

/// One scalar setting: its shared key and where this device keeps it.
struct SettingsSyncBinding {
    let key: SettingsSync.Key
    let localKey: String
    let defaultValue: SettingsSync.Value
    /// Unset means "as the device has it", which is neither on nor off: the
    /// first explicit choice is a change even when it equals `defaultValue`.
    var unsetFollowsDevice = false
    /// Runs after a remote value is written, for stores that cache it.
    var didApply: (@MainActor () -> Void)?
    /// Runs instead when the value is another account's.
    var didSwitch: (@MainActor () -> Void)?

    func read(_ defaults: UserDefaults) -> SettingsSync.Value {
        switch defaultValue {
        case .bool(let fallback): return .bool(defaults.object(forKey: localKey) as? Bool ?? fallback)
        case .int(let fallback): return .int(defaults.object(forKey: localKey) as? Int ?? fallback)
        case .string(let fallback): return .string(defaults.string(forKey: localKey) ?? fallback)
        case .layout, .menuLayout: return defaultValue
        }
    }

    func write(_ value: SettingsSync.Value, to defaults: UserDefaults) {
        switch value {
        case .bool(let bool): defaults.set(bool, forKey: localKey)
        case .int(let int): defaults.set(int, forKey: localKey)
        case .string(let string): defaults.set(string, forKey: localKey)
        case .layout, .menuLayout: break
        }
    }

    func isExplicit(_ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: localKey) != nil
    }

    /// The value as the last-known snapshot keeps it, for spotting changes.
    func snapshotValue(_ defaults: UserDefaults) -> String {
        if unsetFollowsDevice, !isExplicit(defaults) { return Self.followingDevice }
        return SettingsSync.encodeValue(read(defaults))
    }

    static let followingDevice = "device"

    /// Nil for a name missing from the key table: that setting just does not
    /// sync, rather than the app crashing at launch.
    static func binding(_ name: String, local: String? = nil, _ fallback: SettingsSync.Value,
                        unsetFollowsDevice: Bool = false,
                        didSwitch: (@MainActor () -> Void)? = nil,
                        didApply: (@MainActor () -> Void)? = nil) -> SettingsSyncBinding? {
        guard let key = SettingsSync.key(name) else {
            logger.error("Settings sync: no key named \(name, privacy: .public); skipped")
            return nil
        }
        return SettingsSyncBinding(key: key, localKey: local ?? name, defaultValue: fallback,
                                   unsetFollowsDevice: unsetFollowsDevice, didApply: didApply, didSwitch: didSwitch)
    }

    /// This platform's scalar settings.
    @MainActor static var platform: [SettingsSyncBinding] {
        var bindings: [SettingsSyncBinding?] = [
            binding("autoPlayNextEpisode", .bool(true)),
            binding("autoSkipIntro", .bool(false)),
            binding("autoSkipCredits", .bool(false)),
            binding("resumeThresholdSeconds", .int(30)),
            binding("forceDirectPlay", .bool(false)),
            binding("subtitlesEnabled", .bool(false)),
            binding("preferredAudioLanguage", .string("")),
            binding("preferredSubtitleLanguage", .string("")),
            binding("tvShuffleMode", .string(PlaybackSettings.defaultTVShuffleMode.rawValue)),
            binding("defaultViewMode", local: VideoViewModeStore.defaultModeKey, .string(VideoViewMode.normal.rawValue),
                    didSwitch: { VideoViewModeStore.shared.startOver() },
                    didApply: { VideoViewModeStore.shared.reloadDefault() }),
            binding("showQualityBadges", .bool(true)),
            binding("showReviewRatings", .bool(true)),
            binding("useEpisodeRatings", .bool(false)),
        ]
        #if os(tvOS)
        bindings.append(binding(ClockTime.settingKey, .bool(false)))
        #else
        bindings.append(binding(ClockTime.settingKey, .bool(false), unsetFollowsDevice: true) {
            // Written straight to the defaults: redraw the times on screen.
            PlaybackSettings.shared.objectWillChange.send()
        })
        #endif
        return bindings.compactMap { $0 }
    }
}

/// Keeps this device's synced settings in step with the user's
/// `sashimi-settings` entry (WORK-106). Records a stamp whenever a synced
/// setting changes here, however it changed, for the account it changed under
/// (`SettingsSyncAccounts`); reconciles on launch, on return
/// to the foreground, on a server or user switch, when sync is turned on and
/// shortly after a local change. Makes no network call while sync is off.
@MainActor
final class SettingsSyncService {
    static let shared = SettingsSyncService()

    static let enabledKey = "settingsSyncEnabled"
    static let toggleFooter = String(localized: "Playback, display and Home row choices follow you to every Sashimi app signed in as you on this server. Turn off to keep this device's settings to itself.")
    static let stampsKey = "settingsSyncStamps"
    /// How far an earlier version had got with each setting (`SettingsSyncAccounts`).
    static let seenKey = "settingsSyncSeen"
    static let snapshotKey = "settingsSyncSnapshot"
    static let layoutCacheKey = "settingsSyncLayoutCache"

    var layoutSource: SettingsSyncLayoutSource? {
        didSet { observeLayout() }
    }

    var sideMenuSource: SettingsSyncSideMenuSource? {
        didSet { observeSideMenu() }
    }

    private let defaults: UserDefaults
    /// The client bound to the active server, nil when there is none. Not
    /// `JellyfinClient.shared`: a server-scoped detail route or an Add Server
    /// probe repoints that, and a reconcile meanwhile read and wrote this
    /// account's settings into another server's DisplayPreferences (#999).
    private let client: @MainActor () -> JellyfinClient?
    /// The active server's capabilities: no settings sync on Plex.
    private let capabilities: @MainActor () -> ServerCapabilities
    /// The active account, nil while signed out or not restored yet.
    private let account: @MainActor () -> SettingsSyncAccount?
    private let savedAccounts: @MainActor () -> [SettingsSyncAccount]
    private let accounts: SettingsSyncAccounts
    private let now: () -> Int64
    private let bindings: [SettingsSyncBinding]
    private let pushDelay: Duration
    private var started = false
    /// Set while remote values are written: each write posts a change
    /// notification, and between the writes the snapshot and the settings
    /// briefly disagree. None of that is a local change.
    private var isApplying = false
    private var lastEnabled: Bool
    private var defaultsObserver: NSObjectProtocol?
    private var layoutObserver: AnyCancellable?
    private var sideMenuObserver: AnyCancellable?
    private var appObservers: [AnyCancellable] = []
    private var inFlight: Task<Void, Never>?
    private var pendingPush: Task<Void, Never>?

    init(defaults: UserDefaults = .standard,
         client: @escaping @MainActor () -> JellyfinClient? = SettingsSyncService.activeServerClient,
         now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
         bindings: [SettingsSyncBinding]? = nil,
         pushDelay: Duration = .seconds(1), capabilities: @escaping @MainActor () -> ServerCapabilities = { SessionManager.shared.activeCapabilities },
         account: @escaping @MainActor () -> SettingsSyncAccount? = { SessionManager.shared.activeServer.map(SettingsSyncAccount.init) },
         savedAccounts: @escaping @MainActor () -> [SettingsSyncAccount] = { (SessionManager.shared.savedServers ?? []).map(SettingsSyncAccount.init) }) {
        self.defaults = defaults
        self.client = client
        self.capabilities = capabilities
        self.account = account
        self.savedAccounts = savedAccounts
        self.accounts = SettingsSyncAccounts(defaults: defaults)
        self.now = now
        self.bindings = bindings ?? SettingsSyncBinding.platform
        self.pushDelay = pushDelay
        self.lastEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    var isEnabled: Bool {
        get { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.enabledKey) }
    }

    /// Stamps by key, as stored.
    var stamps: [String: Int64] {
        get { (defaults.dictionary(forKey: Self.stampsKey) ?? [:]).compactMapValues { ($0 as? NSNumber)?.int64Value } }
        set { defaults.set(newValue.mapValues { NSNumber(value: $0) }, forKey: Self.stampsKey) }
    }

    private var seen: [String: Int64] {
        (defaults.dictionary(forKey: Self.seenKey) ?? [:]).compactMapValues { ($0 as? NSNumber)?.int64Value }
    }

    private var snapshot: [String: String] {
        get { defaults.dictionary(forKey: Self.snapshotKey) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: Self.snapshotKey) }
    }

    private var layoutCache: [String: String] {
        get { defaults.dictionary(forKey: Self.layoutCacheKey) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: Self.layoutCacheKey) }
    }

    /// Notes the settings as they are and starts watching for changes. Call
    /// once at launch, before any setting can change.
    func start() {
        guard !started else { return }
        started = true
        noteLocalChanges()
        layoutChanged()
        sideMenuChanged()
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.noteLocalChanges() }
        }
    }

    /// The app's entry point, from its `init` (before anything can change a
    /// setting, so the first change is stamped). Reconciles on every signed-in
    /// session (launch, server or user switch) and on each return to the
    /// foreground.
    func startApp(layout: SettingsSyncLayoutSource, sideMenu: SettingsSyncSideMenuSource) {
        layoutSource = layout
        sideMenuSource = sideMenu
        start()
        let session = SessionManager.shared
        appObservers = [
            // Every account, one that does not sync (Plex) too: its changes
            // are not the last account's.
            session.objectWillChange
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.followAccount() },
            session.objectWillChange
                .receive(on: DispatchQueue.main)
                .map { Self.syncIdentity(isAuthenticated: session.isAuthenticated, session: session.activeSessionIdentity, userId: session.currentUser?.id, capabilities: session.activeCapabilities) }
                .removeDuplicates()
                .sink { [weak self] identity in
                    guard identity != nil else { return }
                    Task { await self?.reconcile() }
                },
            NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
                .sink { [weak self] _ in Task { await self?.reconcile() } },
        ]
    }

    // MARK: Accounts

    /// Makes the live settings the active account's, before anything is
    /// compared, stamped or sent. Saving the active server posts a defaults
    /// change, so this runs before the new account's screens are drawn.
    private func followAccount() {
        guard !isApplying, let account = account() else { return }
        guard !(accounts.isSettled && accounts.owner == account.key) else { return }
        // A change not noted yet is still the last account's.
        if accounts.isSettled { recordChanges() }
        isApplying = true
        let replaced = accounts.enter(account, saved: savedAccounts()) { serverID in
            var keys = Dictionary(bindings.map { ($0.key.name, [$0.localKey]) }, uniquingKeysWith: +)
            if let layoutSource { keys[layoutSource.stampKey(serverID: serverID)] = layoutSource.settingKeys(serverID: serverID) }
            if let sideMenuSource { keys[sideMenuSource.stampKey(serverID: serverID)] = sideMenuSource.settingKeys(serverID: serverID) }
            return keys
        }
        if replaced {
            // Its reconcile would be the new account's, which has its own.
            pendingPush?.cancel()
            layoutSource?.reload()
            sideMenuSource?.reload()
            bindings.forEach { ($0.didSwitch ?? $0.didApply)?() }
        }
        isApplying = false
        recordChanges()
        layoutChanged()
        sideMenuChanged()
    }

    // MARK: Local changes

    /// Compares every scalar setting with its last known value and stamps a
    /// changed one. One never seen before is only noted: a value that was
    /// there already could be anybody's, so it is shown but never written.
    @discardableResult
    private func recordChanges() -> Bool {
        var snapshot = self.snapshot
        var stamps = self.stamps
        var changed = false
        for binding in bindings {
            let encoded = binding.snapshotValue(defaults)
            let previous = snapshot.updateValue(encoded, forKey: binding.key.name)
            if let previous, previous != encoded {
                stamps[binding.key.name] = now()
                changed = true
            }
        }
        if snapshot != self.snapshot { self.snapshot = snapshot }
        if stamps != self.stamps { self.stamps = stamps }
        return changed
    }

    /// Stamps what changed, under the account it changed for, and sends it.
    func noteLocalChanges() {
        guard !isApplying else { return }
        followAccount()
        let changed = recordChanges()

        let enabled = isEnabled
        let turnedOn = enabled && !lastEnabled
        lastEnabled = enabled
        if turnedOn {
            Task { await reconcile() }
        } else if changed {
            schedulePush()
        }
    }

    private func observeLayout() {
        layoutObserver = layoutSource?.changes
            .sink { [weak self] in self?.layoutChanged() }
        if started { layoutChanged() }
    }

    /// The rows changed. A move or a switch is the user's edit (stamp = now);
    /// rows arriving on their own (a new library) are placed by the last
    /// synced layout instead.
    func layoutChanged() {
        followAccount()
        guard let source = layoutSource, let current = source.currentLayout() else { return }
        let key = source.stampKey
        let encoded = SettingsSync.encodeValue(.layout(current))
        guard let previousEncoded = snapshot[key] else {
            snapshot[key] = encoded
            // The rows just became known (a fresh tvOS install, a server
            // switch): a remote layout may be waiting for them.
            schedulePush()
            return
        }
        guard previousEncoded != encoded else { return }
        snapshot[key] = encoded
        guard case .layout(let previous)? = SettingsSync.decodeValue(previousEncoded, kind: .layout) else { return }
        if SettingsSync.isLayoutEdit(from: previous, to: current) {
            stamps[key] = now()
            schedulePush()
            return
        }
        let grew = !Set(current.map(\.id)).isSubset(of: previous.map(\.id))
        guard grew, let cached = layoutCache[key],
              case .valid(let synced) = SettingsSync.decode(cached, kind: .layout),
              synced.t == stamps[key] ?? seen[key], case .layout(let layout) = synced.value else { return }
        let placed = SettingsSync.applyLayout(local: current, remote: layout)
        guard placed != current else { return }
        snapshot[key] = SettingsSync.encodeValue(.layout(placed))
        source.apply(placed)
    }

    private func observeSideMenu() {
        sideMenuObserver = sideMenuSource?.changes
            .sink { [weak self] in self?.sideMenuChanged() }
        if started { sideMenuChanged() }
    }

    /// The side menu changed. A new saved order (a move in the unified
    /// editor) or a menu switch is the user's edit; rows coming, going or
    /// moving on their own, and the migration's Search, are not.
    func sideMenuChanged() {
        followAccount()
        guard let source = sideMenuSource, source.currentRows() != nil else { return }
        let key = source.stampKey
        let signature = source.editSignature
        guard let previous = snapshot[key] else {
            snapshot[key] = signature
            schedulePush()
            return
        }
        guard previous != signature else { return }
        snapshot[key] = signature
        stamps[key] = now()
        schedulePush()
    }

    private func schedulePush() {
        guard isEnabled else { return }
        pendingPush?.cancel()
        let delay = pushDelay
        pendingPush = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.reconcile()
        }
    }

    /// Waits for a scheduled push to finish (tests).
    func waitForPendingWork() async {
        await pendingPush?.value
        await inFlight?.value
    }
}

// MARK: - Reconcile

extension SettingsSyncService {
    /// Reads the entry once, applies newer remote values, and writes newer
    /// local ones in one POST. Calls run one at a time.
    func reconcile() async {
        let previous = inFlight
        let task = Task { [weak self] in
            await previous?.value
            await self?.performReconcile()
        }
        inFlight = task
        await task.value
    }

    private func performReconcile() async {
        guard isEnabled, capabilities().settingsSync else { return }
        noteLocalChanges()
        // The client is this account's for good, so a write already on its
        // way when the account changes still goes where it belongs.
        guard let account = account(), accounts.owner == account.key, let client = client() else { return }
        let stored: Data
        do {
            stored = try await client.getDisplayPreferences(id: SettingsSync.preferencesId, client: SettingsSync.preferencesClient)
        } catch {
            if case JellyfinError.notConfigured = error { return }
            logger.error("Settings sync read failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        // The answer is no use to another account that became active meanwhile.
        noteLocalChanges()
        guard isEnabled, self.account() == account, accounts.owner == account.key else { return }
        let remote = SettingsSync.customPrefs(in: stored)
        var writes: [String: String] = [:]
        reconcileScalars(remote: remote, writes: &writes)
        reconcileLayout(remote: remote, writes: &writes)
        reconcileSideMenu(remote: remote, writes: &writes)
        guard !writes.isEmpty else { return }
        let body = SettingsSync.displayPreferencesBody(stored: stored, writes: writes)
        do {
            try await client.saveDisplayPreferences(id: SettingsSync.preferencesId, client: SettingsSync.preferencesClient, body: body)
        } catch {
            logger.error("Settings sync write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func reconcileScalars(remote: [String: String], writes: inout [String: String]) {
        var stamps = self.stamps
        let seen = self.seen
        var snapshot = self.snapshot
        var applied: [(SettingsSyncBinding, SettingsSync.Value)] = []
        for binding in bindings {
            let name = binding.key.name
            let local = binding.read(defaults)
            let decision = SettingsSync.decide(kind: binding.key.kind, localValue: local, localStamp: stamps[name], seen: seen[name],
                                               remote: SettingsSync.decode(remote[name], kind: binding.key.kind))
            switch decision {
            case .apply(let stamped):
                // Recorded before the write, so the change notification the
                // write posts is not taken for a local change.
                stamps[name] = stamped.t
                snapshot[name] = SettingsSync.encodeValue(stamped.value)
                applied.append((binding, stamped.value))
            case .write(let t):
                writes[name] = SettingsSync.encode(.init(value: local, t: t))
            case .none:
                break
            }
        }
        isApplying = true
        self.stamps = stamps
        self.snapshot = snapshot
        for (binding, value) in applied {
            binding.write(value, to: defaults)
        }
        isApplying = false
        applied.forEach { $0.0.didApply?() }
    }

    private func reconcileLayout(remote: [String: String], writes: inout [String: String]) {
        guard let source = layoutSource, let local = source.currentLayout() else { return }
        let key = source.stampKey
        let decoded = SettingsSync.decode(remote[SettingsSync.homeRowsKey], kind: .layout)
        switch SettingsSync.decide(kind: .layout, localValue: .layout(local), localStamp: stamps[key], seen: seen[key], remote: decoded) {
        case .apply(let stamped):
            guard case .layout(let layout) = stamped.value else { return }
            let applied = SettingsSync.applyLayout(local: local, remote: layout)
            stamps[key] = stamped.t
            snapshot[key] = SettingsSync.encodeValue(.layout(applied))
            layoutCache[key] = SettingsSync.encode(stamped)
            guard applied != local else { return }
            let menu = sideMenuSource
            let menuBefore = menu?.entriesBeforeRowsMove()
            source.apply(applied)
            // Applying `homeRows` moves only the rows, never a menu-only
            // entry; that is not a side-menu edit either.
            if let menu, let menuBefore {
                menu.keepMenuSlots(of: menuBefore)
                if snapshot[menu.stampKey] != nil { snapshot[menu.stampKey] = menu.editSignature }
            }
        case .write(let t):
            var remoteLayout: [SettingsSync.LayoutEntry]?
            if case .valid(let stamped) = decoded, case .layout(let layout) = stamped.value { remoteLayout = layout }
            let written = SettingsSync.Stamped(value: .layout(SettingsSync.writeLayout(local: local, remote: remoteLayout)), t: t)
            let encoded = SettingsSync.encode(written)
            writes[SettingsSync.homeRowsKey] = encoded
            layoutCache[key] = encoded
        case .none:
            break
        }
    }

    /// After `reconcileLayout`, so the rows it applied are the ones the side
    /// menu's order lands on. When both keys carry an order, the newer `t`
    /// decides the rows' relative order (`rowsFromMenu`).
    private func reconcileSideMenu(remote: [String: String], writes: inout [String: String]) {
        guard let source = sideMenuSource, let local = source.currentLayout() else { return }
        let key = source.stampKey
        let decoded = SettingsSync.decode(remote[SettingsSync.sideMenuKey], kind: .menuLayout)
        switch SettingsSync.decide(kind: .menuLayout, localValue: .menuLayout(local), localStamp: stamps[key], seen: seen[key], remote: decoded) {
        case .apply(let stamped):
            guard case .menuLayout(let layout) = stamped.value else { return }
            let rowsStamp = layoutSource.flatMap { stamps[$0.stampKey] ?? seen[$0.stampKey] } ?? 0
            stamps[key] = stamped.t
            source.apply(remote: layout, rowsFromMenu: stamped.t > rowsStamp)
            // Neither the new order nor rows it moved are local edits; the
            // change notifications they post arrive after these.
            snapshot[key] = source.editSignature
            if let rows = layoutSource, let current = rows.currentLayout() {
                snapshot[rows.stampKey] = SettingsSync.encodeValue(.layout(current))
            }
        case .write(let t):
            var remoteLayout: [SettingsSync.MenuEntry]?
            if case .valid(let stamped) = decoded, case .menuLayout(let layout) = stamped.value { remoteLayout = layout }
            let written = SettingsSync.writeOrder(local: local, remote: remoteLayout, id: \.id)
            writes[SettingsSync.sideMenuKey] = SettingsSync.encode(.init(value: .menuLayout(written), t: t))
        case .none:
            break
        }
    }
}

extension SettingsSyncService {
    /// Who settings sync for: the signed-in session and user, or nil (no
    /// sync) when signed out or on a server without settings sync (Plex).
    static func syncIdentity(isAuthenticated: Bool, session: String, userId: String?,
                             capabilities: ServerCapabilities) -> String? {
        guard isAuthenticated, capabilities.settingsSync else { return nil }
        return "\(session):\(userId ?? "")"
    }
}

extension SettingsSyncService {
    /// The active server's own scoped client (see `client`).
    static func activeServerClient() -> JellyfinClient? {
        let session = SessionManager.shared
        return session.activeServerId.flatMap { session.makeClient(for: $0) }
    }
}
