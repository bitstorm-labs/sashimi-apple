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

    func contains(_ address: String) -> Bool {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard parts.count == 4 else { return false }
        return parts.reduce(0) { $0 << 8 | UInt32($1) } & mask == self.address & mask
    }

    static func text(_ address: UInt32) -> String {
        [24, 16, 8, 0].map { String(address >> $0 & 0xFF) }.joined(separator: ".")
    }
}

extension LocalSubnet {
    /// Wi-Fi and wired only, by what the system says they are: cellular, a VPN
    /// and a hotspot this device shares are none of these.
    static func current() async -> [LocalSubnet] {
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
}
