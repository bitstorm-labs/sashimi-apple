import Foundation

/// One show's "Keep next episodes downloaded" setting.
struct KeepNextEpisodesSetting: Codable, Equatable {
    let serverID: String
    let seriesId: String
    var count: Int
    /// Quality used for the episodes this setting queues.
    var qualityRaw: String

    var quality: DownloadQuality {
        DownloadQuality(rawValue: qualityRaw) ?? .high
    }
}

/// The per-show "Keep next episodes downloaded" settings, keyed by server and
/// series and persisted as one JSON blob in UserDefaults. Not SwiftData: the
/// setting outlives the show's downloads and needs no migration.
@MainActor
final class KeepNextEpisodesStore: ObservableObject {
    static let shared = KeepNextEpisodesStore()

    static let defaultsKey = "keepNextEpisodesSettings"
    static let removedDefaultsKey = "keepNextEpisodesRemoved"
    static let queuedDefaultsKey = "keepNextEpisodesQueued"
    static let byHandDefaultsKey = "keepNextEpisodesByHand"

    @Published private(set) var settings: [String: KeepNextEpisodesSetting] = [:]
    /// Episodes the user deleted by hand, per show (same keys as `settings`):
    /// Keep Next leaves them alone rather than downloading them straight
    /// back. Cleared for an episode when the user downloads it again.
    private(set) var removed: [String: Set<String>] = [:]
    /// Downloads Keep Next queued itself, by record ID.
    private var queued: Set<String> = []
    /// Downloads the user asked for, by record ID. One in neither set is from
    /// before this was noted.
    private var byHand: Set<String> = []

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([String: KeepNextEpisodesSetting].self, from: data) {
            settings = decoded
        }
        if let data = defaults.data(forKey: Self.removedDefaultsKey),
           let decoded = try? JSONDecoder().decode([String: Set<String>].self, from: data) {
            removed = decoded
        }
        queued = Set(defaults.stringArray(forKey: Self.queuedDefaultsKey) ?? [])
        byHand = Set(defaults.stringArray(forKey: Self.byHandDefaultsKey) ?? [])
    }

    static func key(serverID: String, seriesId: String) -> String {
        "\(serverID)|\(seriesId)"
    }

    func setting(serverID: String?, seriesId: String) -> KeepNextEpisodesSetting? {
        guard let serverID else { return nil }
        return settings[Self.key(serverID: serverID, seriesId: seriesId)]
    }

    /// The kept count for a show, 0 when off.
    func count(serverID: String?, seriesId: String) -> Int {
        setting(serverID: serverID, seriesId: seriesId)?.count ?? 0
    }

    /// Turns the setting on (count > 0) or off (0). Quality is kept from an
    /// existing setting when not given.
    func set(count: Int, quality: DownloadQuality? = nil, serverID: String, seriesId: String) {
        let key = Self.key(serverID: serverID, seriesId: seriesId)
        if count <= 0 {
            settings.removeValue(forKey: key)
            // Off: nothing left for the memory to protect.
            if removed.removeValue(forKey: key) != nil { persistRemoved() }
        } else {
            let qualityRaw = quality?.rawValue ?? settings[key]?.qualityRaw ?? DownloadQuality.high.rawValue
            settings[key] = KeepNextEpisodesSetting(
                serverID: serverID,
                seriesId: seriesId,
                count: count,
                qualityRaw: qualityRaw
            )
        }
        persist()
    }

    /// Every show with the setting on; turning it off removes the entry.
    var activeSettings: [KeepNextEpisodesSetting] {
        settings.values.sorted { $0.seriesId < $1.seriesId }
    }

    // MARK: - Deliberate removals

    /// The user deleted this episode's download. Only remembered for a show
    /// with Keep Next on: that is the only thing that would bring it back.
    func noteRemoved(itemId: String, serverID: String, seriesId: String) {
        let key = Self.key(serverID: serverID, seriesId: seriesId)
        guard settings[key] != nil, removed[key, default: []].insert(itemId).inserted else { return }
        persistRemoved()
    }

    /// The user downloaded the episode again: Keep Next may manage it again.
    func clearRemoved(itemId: String, serverID: String) {
        var changed = false
        for key in removed.keys where key.hasPrefix("\(serverID)|") {
            if removed[key]?.remove(itemId) != nil {
                changed = true
                if removed[key]?.isEmpty == true { removed.removeValue(forKey: key) }
            }
        }
        if changed { persistRemoved() }
    }

    func removedEpisodes(serverID: String, seriesId: String) -> Set<String> {
        removed[Self.key(serverID: serverID, seriesId: seriesId)] ?? []
    }

    // MARK: - Whose download it is

    func wasQueuedHere(recordID: String) -> Bool { queued.contains(recordID) }

    /// Whether Keep Next may delete it once it is watched: only what it
    /// queued itself. On a Jellyfin server also one with nothing noted: Keep
    /// Next was there before the notes, and always deleted those.
    func mayDelete(recordID: String, on kind: ServerKind) -> Bool {
        if byHand.contains(recordID) { return false }
        return wasQueuedHere(recordID: recordID) || kind == .jellyfin
    }

    /// `byKeepNext` false: the user downloaded it.
    func noteQueued(recordID: String, byKeepNext: Bool) {
        note(recordID, queued: byKeepNext, byHand: !byKeepNext)
    }

    /// The download is gone: a later one with this ID starts afresh.
    func forgetQueued(recordID: String) {
        note(recordID, queued: false, byHand: false)
    }

    /// A download from before there were several servers got one, and with it
    /// another record ID.
    func rebindQueued(from old: String, to new: String) {
        guard queued.contains(old) || byHand.contains(old) else { return }
        noteQueued(recordID: new, byKeepNext: queued.contains(old))
        forgetQueued(recordID: old)
    }

    private func note(_ recordID: String, queued isQueued: Bool, byHand isByHand: Bool) {
        guard queued.contains(recordID) != isQueued || byHand.contains(recordID) != isByHand else { return }
        if isQueued { queued.insert(recordID) } else { queued.remove(recordID) }
        if isByHand { byHand.insert(recordID) } else { byHand.remove(recordID) }
        persistQueued()
    }

    // MARK: - Clearing

    /// Delete All Downloads: every show's setting and memory.
    func removeAll() {
        settings = [:]
        removed = [:]
        queued = []
        byHand = []
        persist()
        persistRemoved()
        persistQueued()
    }

    /// A server was removed (or signed out of): its shows' settings go too.
    /// Its finished downloads stay, so which are the user's own is kept.
    func removeAll(serverID: String) {
        let kept = queued.filter { DownloadRecordKey.split($0)?.serverID != serverID }
        if kept != queued {
            queued = kept
            persistQueued()
        }
        let prefix = "\(serverID)|"
        let settingKeys = settings.keys.filter { $0.hasPrefix(prefix) }
        let removedKeys = removed.keys.filter { $0.hasPrefix(prefix) }
        guard !settingKeys.isEmpty || !removedKeys.isEmpty else { return }
        settingKeys.forEach { settings.removeValue(forKey: $0) }
        removedKeys.forEach { removed.removeValue(forKey: $0) }
        persist()
        persistRemoved()
    }

    private func persistRemoved() {
        if removed.isEmpty {
            defaults.removeObject(forKey: Self.removedDefaultsKey)
        } else if let data = try? JSONEncoder().encode(removed) {
            defaults.set(data, forKey: Self.removedDefaultsKey)
        }
    }

    private func persistQueued() {
        defaults.set(queued.isEmpty ? nil : queued.sorted(), forKey: Self.queuedDefaultsKey)
        defaults.set(byHand.isEmpty ? nil : byHand.sorted(), forKey: Self.byHandDefaultsKey)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
