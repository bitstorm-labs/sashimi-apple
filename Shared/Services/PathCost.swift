import Network

/// What a network path costs the viewer: the one definition both network
/// monitors use, so Auto quality and Wi-Fi-only downloads can't disagree.
struct PathCost: Equatable, Sendable {
    /// Cellular or a personal hotspot.
    let isExpensive: Bool
    /// Low Data Mode.
    let isConstrained: Bool

    /// The path spends data the viewer may not want to spend.
    var isMetered: Bool { isExpensive || isConstrained }

    /// Cellular counts as expensive whatever the system says: with "Allow More
    /// Data on 5G" it reports 5G as not expensive. Only when the path isn't on
    /// Wi-Fi or Ethernet as well: a phone on home Wi-Fi whose path also names
    /// its idle cellular interface must not be held to cellular's limits.
    init(isExpensive: Bool, isConstrained: Bool, usesCellular: Bool, usesWiFi: Bool, usesWiredEthernet: Bool) {
        let isCellularOnly = usesCellular && !usesWiFi && !usesWiredEthernet
        self.isExpensive = isExpensive || isCellularOnly
        self.isConstrained = isConstrained
    }

    init(_ path: NWPath) {
        self.init(
            isExpensive: path.isExpensive, isConstrained: path.isConstrained,
            usesCellular: path.usesInterfaceType(.cellular), usesWiFi: path.usesInterfaceType(.wifi),
            usesWiredEthernet: path.usesInterfaceType(.wiredEthernet)
        )
    }
}
