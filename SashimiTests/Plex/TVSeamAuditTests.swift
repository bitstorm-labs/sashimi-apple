import XCTest
@testable import Sashimi

/// Task 15: the tvOS screens call the active server's client
/// (`SessionManager.currentClient`). What still talks to
/// `JellyfinClient.shared` directly is exactly the allowlist below, each entry
/// tagged with what keeps it off a Plex server. A new direct use fails this
/// test until it is added here on purpose, with its gate.
final class TVSeamAuditTests: XCTestCase {
    /// "path:symbol" (the member read off `JellyfinClient.shared`, or `shared`
    /// when the client itself is passed on) → why it never runs on Plex.
    static let allowlist: [String: String] = [
        // Jellyfin-only features, hidden on Plex (Task 17 capability gates).
        "Sashimi/Views/Detail/MediaDetailView+Actions.swift:deleteItem": "capabilities.deleteItem",
        "Sashimi/Views/Detail/MediaDetailView+Actions.swift:refreshMetadata": "capabilities.refreshMetadata",
        "Sashimi/Views/Components/MediaRow.swift:refreshMetadata": "capabilities.refreshMetadata",
        "Sashimi/Views/Home/HomeView.swift:getItem": "capabilities.channels",
        "Sashimi/Views/Home/GuideView.swift:getItem": "capabilities.channels",
        "Sashimi/Views/Home/ChannelCardView.swift:syncImageURL": "capabilities.channels",
        "Sashimi/Views/Home/ReminderBanner.swift:getItem": "capabilities.channels",
        "Shared/ViewModels/ChannelsViewModel.swift:shared": "capabilities.channels",
        "Shared/ViewModels/GuideViewModel.swift:shared": "capabilities.channels",
        "Shared/ViewModels/ChannelManagementViewModel.swift:shared": "capabilities.channels",
        "Shared/Views/ChannelLogoView.swift:channelLogoURL": "capabilities.channels",
        "Shared/Views/ChannelLogoKeyView.swift:channelLogoURL": "capabilities.channels",
        "Sashimi/Views/Lists/ListDetailView.swift:getRandomItem": "capabilities.lists",
        "Sashimi/Views/Lists/WatchlistTitleView.swift:getItem": "capabilities.lists",
        "Shared/ViewModels/ServerDashboardViewModel.swift:shared": "capabilities.dashboard",
        "Shared/ViewModels/ServerPluginsViewModel.swift:shared": "capabilities.dashboard",
        "Shared/ViewModels/QuickConnectApprovalViewModel.swift:shared": "capabilities.quickConnect",
        "Shared/Services/WatchlistService.swift:default": "capabilities.lists",
        "Shared/Services/SharedListsService.swift:default": "capabilities.lists",
        "Shared/Services/WrappedService.swift:default": "capabilities.wrapped",
        "Shared/Services/WrappedPosterLoader.swift:default": "capabilities.wrapped",
        // Launch services: no Jellyfin call on a Plex-only install (Task 17,
        // testPlexOnlyLaunchMakesNoJellyfinRequests).
        "Shared/Services/RemoteControlCoordinator.swift:shared": "Task 17 launch gate: capabilities.remoteControl",
        "Shared/Services/RemoteControlCoordinator.swift:registerRemoteControlCapabilities":
            "Task 17 launch gate: capabilities.remoteControl",
        // Plex branch beside it: the Plex account's avatar on a Plex server.
        "Shared/Services/SessionManager+Avatar.swift:userImageURL": "kind == .plex uses PlexAccountStore.account.thumb",
        // Not Plex-reachable: Jellyfin sign-in and the shared client's own
        // lifecycle, or plumbing that carries no server identity.
        "Shared/Services/SessionManager.swift:authenticate": "not Plex-reachable (Jellyfin sign-in)",
        "Shared/Services/SessionManager.swift:authenticateWithQuickConnect": "not Plex-reachable (Jellyfin sign-in)",
        "Shared/Services/SessionManager.swift:getPublicSystemInfo": "not Plex-reachable (Jellyfin sign-in)",
        "Shared/Services/SessionManager.swift:configure": "not Plex-reachable (Jellyfin activation)",
        "Shared/Services/SessionManager.swift:clearCredentials": "not Plex-reachable (clears the Jellyfin client)",
        "Shared/Services/SessionManager.swift:startBandwidthMeasurement": "not Plex-reachable (Jellyfin activation)",
        "Shared/Services/SessionManager.swift:probeReachability": "not Plex-reachable (probeActiveServer's Jellyfin branch)",
        "Shared/Services/SessionManager.swift:shared": "currentClient's Jellyfin answer",
        "Shared/ViewModels/PlayerViewModel.swift:shared": "fallback only with no server id (makeMediaClient first)",
        "Shared/Services/SubtitleManager.swift:urlSession": "not Plex-reachable (session plumbing, no token)",
        "Shared/Services/SashimiImagePipeline.swift:certificateDelegate": "not Plex-reachable (TLS trust plumbing)",
        // The one trust-aware session factory (#999): the certificate policy
        // every session shares, Plex's included. It carries no server identity.
        "Shared/Services/CredentialRedirectGuard.swift:certificateDelegate": "TLS trust plumbing (TrustedSessions)",
        "Shared/Services/SeerrClient.swift:certificateDelegate": "TLS trust plumbing (Seerr's rejected-certificate message)"
    ]

    /// Where each capability tag's gate is checked: every file listed must
    /// test that flag (`capabilities.<flag>` or `capabilities().<flag>`), so a tag is a real check, not
    /// a promise. Files are the screens or services that keep the allowlisted
    /// use from running on Plex.
    static let gates: [String: [String]] = [
        // Delete and Refresh Metadata go through the one shared rule
        // (`ItemServerActions`, which also needs admin / CanDelete); the
        // screens that offer them must use it (`testServerActionsUseTheSharedRule`).
        "deleteItem": ["Shared/Services/MediaServer/ServerCapabilities.swift"],
        "favorites": ["Sashimi/Views/Detail/MediaDetailView+Actions.swift", "Sashimi/Views/Detail/MediaDetailView+MoreMenu.swift"],
        "refreshMetadata": ["Shared/Services/MediaServer/ServerCapabilities.swift"],
        // PersonDetailView opens only from the cast row.
        "personFilmography": ["Sashimi/Views/Detail/MediaDetailView+Cast.swift"],
        // SashimiTV: the rail entry (guide), the Home row's model, reminders,
        // and channel management.
        "channels": ["Shared/Models/RailOrder.swift", "Shared/ViewModels/ChannelsViewModel.swift",
                     "Sashimi/Views/Home/ReminderBanner.swift", "Shared/ViewModels/ChannelManagementViewModel.swift"],
        // Lists: the rail entry, Home's list rows, the plugin's features.
        "lists": ["Shared/Models/RailOrder.swift", "Sashimi/Views/Home/HomeView.swift",
                  "Shared/ViewModels/WatchlistV2ViewModels.swift"],
        // The Dashboard rail entry, and Settings' Server Plugins row and load.
        "dashboard": ["Shared/Models/RailOrder.swift", "Sashimi/Views/Library/SettingsView.swift",
                      "Shared/ViewModels/ServerPluginsViewModel.swift"],
        // Approval is an iOS screen (Plex is tvOS-only in v1), gated anyway.
        "quickConnect": ["SashimiMobile/Views/Settings/MobileSettingsView.swift"],
        "settingsSync": ["Shared/Services/SettingsSyncService.swift"],
        // Not an allowlist entry (WrappedService takes the client), gated anyway.
        "wrapped": ["Shared/ViewModels/WrappedStore.swift"],
        // The coordinator's socket follows SessionManager.remoteControlIdentity.
        "remoteControl": ["Shared/Services/SessionManager.swift"]
    ]

    /// The capability flag an allowlist tag names, or nil for a tag that is
    /// not a capability gate.
    static func capabilityFlag(in tag: String) -> String? {
        guard let range = tag.range(of: "capabilities.") else { return nil }
        return String(tag[range.upperBound...].prefix { $0.isLetter || $0.isNumber })
    }

    /// Carried from Task 15: every "capabilities.*" or "Task 17 launch gate"
    /// tag names a gate listed in `gates`, and every gate there is a real
    /// ServerCapabilities flag that Plex turns off whose files check it.
    func testEveryCapabilityTagHasARealGate() throws {
        for (entry, tag) in Self.allowlist where tag.hasPrefix("capabilities.") || tag.hasPrefix("Task 17 launch gate") {
            let flag = try XCTUnwrap(Self.capabilityFlag(in: tag), "\(entry): tag names no capability")
            XCTAssertNotNil(Self.gates[flag], "\(entry): no gate listed for \(flag)")
        }
        let flags: [String: Bool] = Dictionary(uniqueKeysWithValues: Mirror(reflecting: ServerCapabilities.plex).children.compactMap { child in
            guard let label = child.label, let value = child.value as? Bool else { return nil }
            return (label, value)
        })
        let jellyfinFlags = Mirror(reflecting: ServerCapabilities.jellyfin).children
        for (flag, files) in Self.gates {
            XCTAssertEqual(flags[flag], false, "\(flag) is not a ServerCapabilities flag Plex turns off")
            XCTAssertTrue(jellyfinFlags.contains { $0.label == flag && ($0.value as? Bool) == true }, "Jellyfin keeps \(flag)")
            let check = try NSRegularExpression(pattern: "apabilities(\\(\\))?\\.\(flag)\\b")
            for file in files {
                let text = try String(contentsOf: Self.repoRoot.appendingPathComponent(file), encoding: .utf8)
                    .split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                    .joined(separator: "\n")
                XCTAssertNotNil(check.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), "\(file) does not check capabilities.\(flag)")
            }
        }
    }

    /// The screens behind the Delete / Refresh Metadata allowlist entries
    /// gate them with `ItemServerActions` (which checks the capability).
    func testServerActionsUseTheSharedRule() throws {
        let uses: [String: [String]] = [
            "Sashimi/Views/Detail/MediaDetailView+Actions.swift": ["serverActions.delete", "serverActions.refreshMetadata"],
            "Sashimi/Views/Detail/MediaDetailView+MoreMenu.swift": ["serverActions.delete", "serverActions.refreshMetadata"],
            "Sashimi/Views/Components/MediaRow.swift": ["itemServerActions(for: item, serverID: nil).refreshMetadata"]
        ]
        for (file, checks) in uses {
            let text = try String(contentsOf: Self.repoRoot.appendingPathComponent(file), encoding: .utf8)
            for check in checks {
                XCTAssertTrue(text.contains(check), "\(file) does not gate with \(check)")
            }
        }
    }

    func testDirectJellyfinCallsAreOnlyGatedJellyfinFeatures() throws {
        let found = try Self.directSharedClientUses(in: ["Sashimi", "Shared"])
        XCTAssertFalse(found.isEmpty, "the source tree was not found")
        let allowed = Set(Self.allowlist.keys)
        XCTAssertEqual(found.subtracting(allowed).sorted(), [], "new direct uses: move them or allowlist them with a gate")
        XCTAssertEqual(allowed.subtracting(found).sorted(), [], "stale allowlist entries")
    }

    /// A title page may belong to a saved server other than the active one
    /// (a Siri or Spotlight route while Plex is active), so its calls go
    /// through `screenClient(forServerID:)`, never the active client directly.
    func testTitlePageCallsGoThroughTheScreenClient() throws {
        let folder = Self.repoRoot.appendingPathComponent("Sashimi/Views/Detail")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }
        XCTAssertFalse(files.isEmpty, "found no title-page files to scan")
        for file in files {
            let text = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
                .split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            XCTAssertFalse(text.contains("currentClient"), "Views/Detail/\(file) calls the active client, not the page's server")
        }
    }

    /// LibraryView keeps asking a show library for series: Plex's Watched
    /// filter for shows (`type=2`, `unwatchedLeaves=0`) needs that type.
    func testLibraryGridAsksShowLibrariesForSeries() {
        XCTAssertEqual(LibraryDetailView.includeTypes(for: "tvshows"), [.series])
        XCTAssertEqual(LibraryDetailView.includeTypes(for: "movies"), [.movie])
        XCTAssertNil(LibraryDetailView.includeTypes(for: "homevideos"))
        XCTAssertNil(LibraryDetailView.includeTypes(for: nil))
    }

    // MARK: - Scanner

    /// The repo root, from this file's own path (the simulator reads the
    /// host's file system).
    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Plex
            .deletingLastPathComponent()  // SashimiTests
            .deletingLastPathComponent()
    }

    /// Every `JellyfinClient.shared` outside a comment, as "path:symbol".
    static func directSharedClientUses(in folders: [String]) throws -> Set<String> {
        let regex = try NSRegularExpression(pattern: #"JellyfinClient\.shared(?:\.([A-Za-z_][A-Za-z0-9_]*))?"#)
        let defaulted = try NSRegularExpression(pattern: #"\b\w*Client\??\s*=\s*\.shared\b"#)
        var uses: Set<String> = []
        let fileManager = FileManager.default
        for folder in folders {
            let base = repoRoot.appendingPathComponent(folder)
            guard let enumerator = fileManager.enumerator(at: base, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in enumerator where file.pathExtension == "swift" {
                let path = folder + file.path.dropFirst(base.path.count)
                let text = try String(contentsOf: file, encoding: .utf8)
                for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                    let code = String(line)
                    if code.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
                    let range = NSRange(code.startIndex..., in: code)
                    // `client: JellyfinClient = .shared`: the same direct use,
                    // which put the season page on Jellyfin while Plex was active.
                    if defaulted.firstMatch(in: code, range: range) != nil { uses.insert("\(path):default") }
                    for match in regex.matches(in: code, range: range) {
                        let symbol = Range(match.range(at: 1), in: code).map { String(code[$0]) } ?? "shared"
                        uses.insert("\(path):\(symbol)")
                    }
                }
            }
        }
        return uses
    }
}
