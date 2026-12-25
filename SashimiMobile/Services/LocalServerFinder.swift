import Foundation

/// Finds Jellyfin servers on the network this device is on, by asking each
/// address in turn. What it finds is only a suggestion for the address field.
///
/// Not the broadcast Apple TV uses (`ServerDiscovery`): iPhone and iPad need an
/// entitlement from Apple to send one, and the Mac's sandbox doesn't let the
/// app read the replies.
///
/// A usual home network (a /24) takes about 5 seconds: 67 addresses a second,
/// and one second for the last ones to answer.
@MainActor
final class LocalServerFinder: ObservableObject {
    enum State: Equatable {
        /// Nobody asked for a search yet.
        case idle
        case searching
        case finished
        /// The system doesn't let this app on the local network.
        case notAllowed
        /// On neither Wi-Fi nor a wired network.
        case noNetwork
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var servers: [ServerDiscovery.DiscoveredServer] = []

    /// Two networks at most, so a search always ends soon.
    static let maxSubnets = 2

    private var search: Task<Void, Never>?
    /// The app stopped being in front during a search. The system's question
    /// about the local network does that, and refuses the search meanwhile.
    private var wasInterrupted = false

    /// Only ever called for a tap, or to finish what a tap began.
    func start(on network: LocalNetwork) {
        search?.cancel()
        wasInterrupted = false
        servers = []
        state = .searching
        search = Task { [weak self] in
            let subnets = await network.subnets().prefix(Self.maxSubnets)
            guard !Task.isCancelled else { return }
            guard !subnets.isEmpty else {
                self?.state = .noNetwork
                return
            }
            await withDiscardingTaskGroup { group in
                for subnet in subnets {
                    for address in subnet.addresses {
                        guard !Task.isCancelled, self?.state == .searching else { return group.cancelAll() }
                        group.addTask { [weak self] in
                            let answer = await network.ask(address, subnet)
                            await self?.take(answer, from: address)
                        }
                        await network.pause()
                    }
                }
            }
            guard !Task.isCancelled, let self, self.state == .searching else { return }
            self.state = .finished
        }
    }

    func stop() {
        search?.cancel()
        search = nil
        wasInterrupted = false
        if state != .finished { state = .idle }
    }

    /// Searches again when the app is back in front after the system's
    /// question, or after a visit to Settings.
    func appIsInFront(_ isInFront: Bool, on network: LocalNetwork) {
        if !isInFront {
            wasInterrupted = wasInterrupted || state == .searching
        } else if wasInterrupted || state == .notAllowed {
            start(on: network)
        }
    }

    private func take(_ answer: LocalAnswer, from address: String) {
        guard !Task.isCancelled, state == .searching else { return }
        switch answer {
        case .nothing:
            break
        case .notAllowed:
            state = .notAllowed
        case .reply(let data):
            guard let server = ServerDiscovery.server(fromReply: data, sourceIP: address),
                  server.url != nil, !servers.contains(where: { $0.id == server.id }) else { return }
            servers.append(server)
        }
    }
}
