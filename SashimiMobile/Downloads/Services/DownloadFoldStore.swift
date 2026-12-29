import Foundation

/// The shows and seasons folded away in Downloads (#1220), kept per server
/// and user. Only what is folded is noted: anything new starts unfolded, and
/// an episode that finishes in a folded season changes nothing here.
@MainActor
final class DownloadFoldStore: ObservableObject {
    static let shared = DownloadFoldStore()

    static let defaultsKey = "downloadsFolded"

    @Published private(set) var folded: Set<String>
    private let defaults: UserDefaults
    /// The user a saved server is signed in as.
    private let userID: @MainActor (_ serverID: String) -> String?

    init(
        defaults: UserDefaults = .standard,
        userID: @escaping @MainActor (String) -> String? = { id in SessionManager.shared.servers.first { $0.id == id }?.userId }
    ) {
        self.defaults = defaults
        self.userID = userID
        folded = Set(defaults.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    func isFolded(_ show: DownloadGroup) -> Bool {
        !folded.isDisjoint(with: keys(of: show))
    }

    func isFolded(_ season: DownloadSeason, in show: DownloadGroup) -> Bool {
        folded.contains(key(of: season, in: show))
    }

    func toggle(_ show: DownloadGroup) {
        if isFolded(show) {
            folded.subtract(keys(of: show))
        } else {
            folded.insert(key(of: show))
        }
        persist()
    }

    func toggle(_ season: DownloadSeason, in show: DownloadGroup) {
        folded.formSymmetricDifference([key(of: season, in: show)])
        persist()
    }

    func removeAll() {
        folded = []
        persist()
    }

    /// A server was removed or signed out of.
    func removeAll(serverID: String) {
        folded = folded.filter { !$0.hasPrefix("\(serverID)|") }
        persist()
    }

    /// What folds the whole show. With one season left there is no season row,
    /// so a season folded earlier keeps its episodes folded under the show.
    private func keys(of show: DownloadGroup) -> Set<String> {
        let seasons = show.seasons
        guard seasons.count == 1 else { return [key(of: show)] }
        return [key(of: show), key(of: seasons[0], in: show)]
    }

    private func key(of show: DownloadGroup) -> String {
        let serverID = show.items.first?.serverID
        return "\(serverID ?? DownloadRecordKey.legacyNamespace)|\(serverID.flatMap(userID) ?? "")|\(show.items.first?.seriesId ?? "")"
    }

    private func key(of season: DownloadSeason, in show: DownloadGroup) -> String {
        "\(key(of: show))|\(season.id)"
    }

    private func persist() {
        defaults.set(folded.sorted(), forKey: Self.defaultsKey)
    }
}
