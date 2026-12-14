import Foundation

/// How good a way of reaching a Plex server is. Lower is better.
enum PlexConnectionTier: Int, Comparable, Sendable {
    case local = 0
    case remoteHTTPS = 1
    case relay = 2

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Chooses which of a Plex server's connections to use. Real servers publish
/// every connection (the local one too) as an `https://*.plex.direct` URL, so
/// the tier comes from plex.tv's `local` and `relay` flags, never the hostname.
struct PlexConnectionPicker: Sendable {
    /// `GET {uri}/identity` with the server token; true when it answers 200.
    typealias Probe = @Sendable (URL) async -> Bool

    /// How long past the budget a slow connection may still win.
    private static let grace: Duration = .seconds(7)

    private let budget: Duration
    private let probe: Probe

    init(budget: Duration = .seconds(3), probe: @escaping Probe) {
        self.budget = budget
        self.probe = probe
    }

    static func tier(_ connection: PlexConnectionInfo) -> PlexConnectionTier {
        if connection.isRelay { return .relay }
        if connection.isLocal { return .local }
        return .remoteHTTPS
    }

    /// Order inside a tier: in the remote tier, a plex.direct host that
    /// encodes a private IPv4 (`192-168-1-20.<hash>.plex.direct`) before the
    /// rest. A server's own LAN address added as a custom connection comes
    /// back from plex.tv as `local=false` and after the public one, so without
    /// this a client at home streamed through the router's public address.
    /// Lower is better.
    static func rank(_ connection: PlexConnectionInfo) -> Int {
        switch tier(connection) {
        case .local: return 0
        case .remoteHTTPS: return encodesPrivateIPv4(connection.uri.host) ? 1 : 2
        case .relay: return 3
        }
    }

    /// Whether `host` is `a-b-c-d.<hash>.plex.direct` with a-b-c-d in
    /// 10/8, 172.16/12 or 192.168/16.
    static func encodesPrivateIPv4(_ host: String?) -> Bool {
        guard let host = host?.lowercased(), host.hasSuffix(".plex.direct"),
              let label = host.split(separator: ".").first else { return false }
        let parts = label.split(separator: "-", omittingEmptySubsequences: false)
        let octets = parts.compactMap { UInt8($0) }
        guard parts.count == 4, octets.count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (10, _), (192, 168): return true
        case (172, 16...31): return true
        default: return false
        }
    }

    /// By tier (private addresses first inside the remote tier), then https
    /// before http, original order kept within each.
    static func ordered(_ connections: [PlexConnectionInfo]) -> [PlexConnectionInfo] {
        func isHTTPS(_ connection: PlexConnectionInfo) -> Bool { connection.uri.scheme?.lowercased() == "https" }
        return connections.enumerated().sorted { lhs, rhs in
            let (lt, rt) = (rank(lhs.element), rank(rhs.element))
            if lt != rt { return lt < rt }
            let (lh, rh) = (isHTTPS(lhs.element), isHTTPS(rhs.element))
            if lh != rh { return lh }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// The connections allowed to carry the server token. `/identity` answers
    /// without a token, so over plain http any host on the path could claim
    /// this server's `machineIdentifier` and then receive the token in clear.
    /// When the server offers any https connection, only https ones count;
    /// a server with no https at all is reached over http only at a local
    /// (non-relay) address.
    static func eligible(_ connections: [PlexConnectionInfo]) -> [PlexConnectionInfo] {
        func isHTTPS(_ connection: PlexConnectionInfo) -> Bool { connection.uri.scheme?.lowercased() == "https" }
        if connections.contains(where: isHTTPS) { return connections.filter(isHTTPS) }
        return connections.filter { $0.isLocal && !$0.isRelay && $0.uri.scheme?.lowercased() == "http" }
    }

    private enum Event: Sendable {
        case answered(index: Int, alive: Bool)
        case budgetElapsed
        case graceElapsed
    }

    /// Probes every connection at once. Within the budget the best-ranked
    /// live connection wins (returning early once nothing better is still
    /// pending).
    /// If none answered in time, the first to answer in the grace window wins.
    /// Only `eligible` connections are probed, so plain http never races https.
    func pick(_ offered: [PlexConnectionInfo]) async -> PlexConnectionInfo? {
        let connections = Self.eligible(offered)
        guard !connections.isEmpty else { return nil }
        let probe = probe, budget = budget
        return await withTaskGroup(of: Event.self) { group -> PlexConnectionInfo? in
            for (index, connection) in connections.enumerated() {
                group.addTask { .answered(index: index, alive: await probe(connection.uri)) }
            }
            group.addTask {
                try? await Task.sleep(for: budget)
                return .budgetElapsed
            }
            group.addTask {
                try? await Task.sleep(for: budget + Self.grace)
                return .graceElapsed
            }

            var alive: [Int] = []        // arrival order
            var pending = Set(connections.indices)
            var budgetElapsed = false
            var result: PlexConnectionInfo?

            loop: while let event = await group.next() {
                switch event {
                case let .answered(index, isAlive):
                    pending.remove(index)
                    if isAlive { alive.append(index) }
                case .budgetElapsed:
                    budgetElapsed = true
                case .graceElapsed:
                    break loop
                }
                if budgetElapsed, let first = best(alive, in: connections) {
                    result = connections[first]
                    break loop
                }
                if let first = best(alive, in: connections) {
                    let bestRank = Self.rank(connections[first])
                    if !pending.contains(where: { Self.rank(connections[$0]) < bestRank }) {
                        result = connections[first]
                        break loop
                    }
                }
                if pending.isEmpty { break loop }
            }
            group.cancelAll()
            return result
        }
    }

    /// Best rank among `alive`; earliest arrival wins within a rank.
    private func best(_ alive: [Int], in connections: [PlexConnectionInfo]) -> Int? {
        var winner: Int?
        for index in alive {
            guard let current = winner else { winner = index; continue }
            if Self.rank(connections[index]) < Self.rank(connections[current]) { winner = index }
        }
        return winner
    }
}

extension PlexConnectionPicker {
    /// The real probe: `GET {uri}/identity`, which Plex answers without a
    /// token. No token is sent: until `machineIdentifier` matches, the host at
    /// that address (an old LAN address may now be another machine) is not
    /// known to be this server. True only for a 200 whose `machineIdentifier`
    /// is this server's. URLSession's async call cancels with its task, so a
    /// slow loser stops as soon as `pick` cancels the group.
    static func identityProbe(
        machineIdentifier: String, defaults: UserDefaults = .standard, session: URLSession
    ) -> Probe {
        { uri in
            var request = URLRequest(url: uri.appendingPathComponent("identity"))
            request.timeoutInterval = 10
            for (field, value) in PlexHTTP.headers(token: nil, defaults: defaults) {
                request.setValue(value, forHTTPHeaderField: field)
            }
            guard let data = try? await PlexHTTP.data(for: request, session: session),
                  let decoded = try? JSONDecoder().decode(PlexResponse<PlexMediaContainer>.self, from: data) else {
                return false
            }
            return decoded.mediaContainer.machineIdentifier == machineIdentifier
        }
    }
}
