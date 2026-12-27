import Foundation
import Network
import os

private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "ServerDiscovery")

/// Discovers Jellyfin servers on the local network.
///
/// Uses Jellyfin's own auto-discovery protocol: broadcast the literal string
/// `Who is JellyfinServer?` to UDP 7359 and collect the JSON replies.
///
/// This previously browsed Bonjour for `_jellyfin._tcp`, which finds nothing --
/// Jellyfin does not advertise that service. Verified with `dns-sd -B` against a
/// live 10.11 server on host networking: zero results, while the UDP broadcast
/// replied immediately. The Roku client has always used this protocol.
///
/// `NSBonjourServices` / `NSLocalNetworkUsageDescription` are still required in
/// Info.plist: the local-network privacy gate covers UDP broadcast too.
///
/// Apple TV only. iPhone and iPad may not broadcast, and the Mac app may not
/// read the replies, without entitlements we don't have: `LocalServerFinder`.
@MainActor
final class ServerDiscovery: ObservableObject {
    @Published private(set) var discoveredServers: [DiscoveredServer] = []
    @Published private(set) var isSearching = false

    private var listenTask: Task<Void, Never>?

    // `nonisolated` because the class is `@MainActor` -- without it these
    // constants inherit main-actor isolation, and `blockingProbe()` (which is
    // deliberately nonisolated, running on a global queue) can't read them.
    // Immutable `let`s of Sendable value types, so there is nothing to race on.
    nonisolated static let discoveryPort: UInt16 = 7359
    nonisolated static let probe = "Who is JellyfinServer?"
    /// Long enough for a busy server to answer, short enough that the UI does
    /// not feel hung when nothing is there.
    nonisolated private static let listenSeconds: TimeInterval = 3

    /// Nobody has more on one network.
    nonisolated static let maxServers = 20

    /// A server that answered. The name and the server id are what it calls
    /// itself; where it is, is where the answer came from.
    struct DiscoveredServer: Identifiable, Hashable {
        /// What it says its Jellyfin id is. Servers copied from one another share it.
        let serverID: String
        let name: String
        let address: String
        let port: Int

        /// For the screen, and what tells one server from another.
        var id: String { "\(address):\(port)" }

        // Discovered servers are addressed over plain HTTP on purpose:
        // discovery only reaches the local network, where Jellyfin's default
        // setup is HTTP, and a self-signed HTTPS guess would fail validation
        // anyway. Users can still type an https:// URL manually.
        var url: URL? {
            URL(string: "http://\(id)")
        }
    }

    /// The subset of Jellyfin's discovery reply we act on.
    private struct DiscoveryReply: Decodable {
        let id: String
        let name: String
        let address: String?

        enum CodingKeys: String, CodingKey {
            case id = "Id"
            case name = "Name"
            case address = "Address"
        }
    }

    func startDiscovery(asking probe: @escaping @Sendable () async -> [DiscoveredServer] = probeNetwork) {
        guard !isSearching else { return }
        isSearching = true
        discoveredServers = []

        listenTask = Task { [weak self] in
            let replies = await probe()
            guard let self, !Task.isCancelled else { return }
            self.discoveredServers = replies
            self.isSearching = false
        }
    }

    /// Broadcasts the probe and gathers replies.
    ///
    /// Runs off the main actor on a blocking BSD socket: Network.framework has
    /// no first-class broadcast send, and a datagram listener would still need
    /// the same receive loop.
    nonisolated static func probeNetwork() async -> [DiscoveredServer] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: blockingProbe())
            }
        }
    }

    nonisolated private static func blockingProbe() -> [DiscoveredServer] {
        let sock = socket(AF_INET, SOCK_DGRAM, 0)
        guard sock >= 0 else {
            logger.error("discovery: socket() failed")
            return []
        }
        defer { close(sock) }

        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))

        // Bounded receive so the loop cannot outlive the window if replies stop.
        var timeout = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var destination = sockaddr_in()
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = discoveryPort.bigEndian
        destination.sin_addr.s_addr = INADDR_BROADCAST

        let payload = Array(probe.utf8)
        let sent = withUnsafePointer(to: &destination) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { addr in
                sendto(sock, payload, payload.count, 0, addr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard sent > 0 else {
            logger.error("discovery: broadcast send failed")
            return []
        }

        var found: [DiscoveredServer] = []
        var buffer = [UInt8](repeating: 0, count: 2048)
        let deadline = Date().addingTimeInterval(listenSeconds)

        while Date() < deadline {
            var from = sockaddr_in()
            var fromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let received = withUnsafeMutablePointer(to: &from) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { addr in
                    recvfrom(sock, &buffer, buffer.count, 0, addr, &fromLength)
                }
            }
            if received < 0 {
                // The receive timeout is a tick; any other error repeats at once,
                // so retrying would spin a core until the window closes.
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { continue }
                logger.error("discovery: receive failed (errno \(errno))")
                break
            }
            guard received > 0 else { continue }

            let sourceIP = String(cString: inet_ntoa(from.sin_addr))
            guard let server = Self.server(fromReply: Data(buffer[0..<received]), sourceIP: sourceIP) else { continue }

            add(server, to: &found)
        }
        return found
    }

    /// Lists each address once.
    nonisolated static func add(_ server: DiscoveredServer, to found: inout [DiscoveredServer]) {
        guard found.count < maxServers, !found.contains(where: { $0.id == server.id }) else { return }
        found.append(server)
    }

    /// Nil for an answer that isn't Jellyfin's.
    ///
    /// Its address is the one the answer came from. The reply's `Address`
    /// carries whatever the admin set as the public URL, often an external
    /// hostname: only its port is of use here.
    nonisolated static func server(fromReply data: Data, sourceIP: String) -> DiscoveredServer? {
        guard let reply = try? JSONDecoder().decode(DiscoveryReply.self, from: data),
              !reply.id.allSatisfy(\.isWhitespace) else { return nil }
        let name = plainName(reply.name)
        return DiscoveredServer(
            serverID: reply.id, name: name.isEmpty ? "Jellyfin" : name, address: sourceIP,
            port: port(fromAdvertised: reply.address) ?? 8096
        )
    }

    /// On one line, of a length a list has room for, and read in the order it
    /// is written.
    nonisolated static func plainName(_ name: String) -> String {
        let unseen: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator]
        let plain = String(String.UnicodeScalarView(name.unicodeScalars.map { unseen.contains($0.properties.generalCategory) ? " " : $0 }))
        return String(plain.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(60))
    }

    /// Pulls the port out of the advertised address, since the reply carries no
    /// separate port field and the server may not be on the default 8096. Nil
    /// for a port that is for https: `url` is http, which that port doesn't speak.
    nonisolated static func port(fromAdvertised address: String?) -> Int? {
        guard let address,
              let components = URLComponents(string: address.contains("://") ? address : "http://\(address)"),
              components.scheme?.lowercased() == "http", let port = components.port, 1...65_535 ~= port
        else { return nil }
        return port
    }

    deinit {
        listenTask?.cancel()
    }
}

extension ServerDiscovery.DiscoveredServer {
    /// What to say beside it when its name doesn't tell it from others: from
    /// those `found` with it, and from those `saved`. A saved server found at
    /// another address is most often the same one, reached from outside until
    /// now, so then this only says where that is.
    func notes(found: [Self], saved: [ServerConfig]) -> [String] {
        let alike = saved.filter { isNamed($0.name) || isNamed($0.displayName) }
        var notes: [String] = []
        let jellyfin = alike.filter { $0.kind == .jellyfin }
        let here = jellyfin.filter { ServerEditRequest.normalize($0.url) == url }
        let candidates = here.isEmpty ? jellyfin : here
        if let other = candidates.first(where: { $0.jellyfinID == serverID }) ?? candidates.first {
            // As the found ones are shown, without http:// or https://.
            let address = other.displayAddress.components(separatedBy: "://").dropFirst().joined(separator: "://")
            let isDifferent = other.jellyfinID.map { $0 != serverID } ?? false
            switch (here.isEmpty, isDifferent) {
            case (true, false):
                notes.append(String(localized: "Same name as your saved server at \(address)"))
            case (true, true):
                notes.append(String(localized: "Same name as your saved server at \(address), but a different server"))
            case (false, true):
                notes.append(String(localized: "Same name and address as your saved server, but a different server"))
            case (false, false):
                break
            }
        } else if !alike.isEmpty {
            notes.append(String(localized: "Same name as your saved Plex server"))
        }
        if found.contains(where: { $0.id != id && isNamed($0.name) }) {
            notes.append(String(localized: "Another server here has the same name"))
        }
        return notes
    }

    private func isNamed(_ other: String) -> Bool {
        name.caseInsensitiveCompare(ServerDiscovery.plainName(other)) == .orderedSame
    }
}
