import Foundation
import Network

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
        subnets: { await LocalSubnet.current() },
        ask: { await askJellyfin(at: $0, on: $1) },
        pause: { try? await Task.sleep(for: .milliseconds(15)) }
    )
}

extension LocalNetwork {
    private static let answerWithin: Duration = .seconds(1)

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
