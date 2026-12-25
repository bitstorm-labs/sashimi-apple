import Foundation
import Network

/// A Wi-Fi or wired network this device is on.
struct LocalSubnet: Sendable {
    /// This device's own address there, and the mask, as numbers.
    let address: UInt32
    let mask: UInt32
    var interface: NWInterface?

    /// Every address that could be a server, this device's own included: on a
    /// Mac it can be. On a network larger than a /24, only the 256 addresses
    /// around this device's own.
    var addresses: [String] {
        let mask = mask | 0xFFFF_FF00
        let first = address & mask, last = first | ~mask
        guard last - first > 2 else { return [] }
        return (first + 1..<last).map(Self.text)
    }

    static func text(_ address: UInt32) -> String {
        [24, 16, 8, 0].map { String(address >> $0 & 0xFF) }.joined(separator: ".")
    }
}

/// What came of asking one address whether Jellyfin is there.
enum LocalAnswer: Sendable {
    case reply(Data)
    case nothing
    /// The system doesn't let this app on the local network: the person said
    /// no, or hasn't answered the question yet.
    case notAllowed
}

/// What `LocalServerFinder` needs of the network. Tests put their own here.
struct LocalNetwork: Sendable {
    var subnets: @Sendable () async -> [LocalSubnet]
    var ask: @Sendable (_ address: String, LocalSubnet) async -> LocalAnswer
    /// Between two addresses, so they aren't all asked at once.
    var pause: @Sendable () async -> Void

    static let live = LocalNetwork(
        subnets: { await currentSubnets() },
        ask: { await askJellyfin(at: $0, on: $1) },
        pause: { try? await Task.sleep(for: .milliseconds(15)) }
    )
}

extension LocalNetwork {
    private static let answerWithin: Duration = .seconds(1)

    /// Wi-Fi and wired only, by what the system says they are: cellular, a VPN
    /// and a hotspot this device shares are none of these.
    private static func currentSubnets() async -> [LocalSubnet] {
        var subnets: [LocalSubnet] = []
        for type in [NWInterface.InterfaceType.wifi, .wiredEthernet] {
            for interface in await interfaces(of: type) {
                guard let (address, mask) = ipv4(of: interface.name),
                      // Two ways onto one network, like a Mac on both.
                      !subnets.contains(where: { $0.address & $0.mask == address & mask }) else { continue }
                subnets.append(LocalSubnet(address: address, mask: mask, interface: interface))
            }
        }
        return subnets
    }

    private static func interfaces(of type: NWInterface.InterfaceType) async -> [NWInterface] {
        let monitor = NWPathMonitor(requiredInterfaceType: type)
        let (paths, continuation) = AsyncStream<NWPath>.makeStream()
        monitor.pathUpdateHandler = { continuation.yield($0) }
        monitor.start(queue: .global(qos: .userInitiated))
        defer { monitor.cancel() }
        for await path in paths { return path.availableInterfaces.filter { $0.type == type } }
        return []
    }

    private static func ipv4(of interface: String) -> (address: UInt32, mask: UInt32)? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        func number(_ socketAddress: UnsafeMutablePointer<sockaddr>) -> UInt32 {
            socketAddress.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
        }
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let entry = entry?.pointee, String(cString: entry.ifa_name) == interface,
                  let address = entry.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                  let mask = entry.ifa_netmask else { continue }
            let found = number(address)
            // 169.254: no network gave this device an address, as on a cable
            // between a Mac and an iPhone.
            guard found >> 16 != 0xA9FE else { continue }
            return (found, number(mask))
        }
        return nil
    }

    /// Jellyfin's own question (see `ServerDiscovery`), to one address. A
    /// connection of its own rather than one socket for all: the Mac's sandbox
    /// only lets an app read what a connected address sends back.
    private static func askJellyfin(at address: String, on subnet: LocalSubnet) async -> LocalAnswer {
        guard let port = NWEndpoint.Port(rawValue: ServerDiscovery.discoveryPort) else { return .nothing }
        let parameters = NWParameters.udp
        // Never through a VPN, whatever it does with the other traffic.
        parameters.requiredInterface = subnet.interface
        let connection = NWConnection(host: NWEndpoint.Host(address), port: port, using: parameters)
        let (answers, continuation) = AsyncStream<LocalAnswer>.makeStream()
        connection.stateUpdateHandler = { [weak connection] state in
            switch state {
            case .ready:
                connection?.send(content: Data(ServerDiscovery.probe.utf8), completion: .contentProcessed { error in
                    if error != nil { continuation.yield(.nothing) }
                })
            case .waiting:
                if connection?.currentPath?.unsatisfiedReason == .localNetworkDenied { continuation.yield(.notAllowed) }
            case .failed:
                continuation.yield(.nothing)
            default:
                break
            }
        }
        // The reason can come after the state.
        connection.pathUpdateHandler = { path in
            if path.unsatisfiedReason == .localNetworkDenied { continuation.yield(.notAllowed) }
        }
        connection.receiveMessage { data, _, _, _ in continuation.yield(data.map(LocalAnswer.reply) ?? .nothing) }
        connection.start(queue: .global(qos: .userInitiated))
        let timeout = Task {
            try? await Task.sleep(for: answerWithin)
            continuation.yield(.nothing)
        }
        defer {
            timeout.cancel()
            connection.cancel()
        }
        for await answer in answers { return answer }
        return .nothing
    }
}
