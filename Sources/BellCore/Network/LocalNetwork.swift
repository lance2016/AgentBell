import Darwin
import Foundation
import SystemConfiguration

/// This Mac's side of the network as the 本机网络 card shows it: each interface in use
/// with its addresses and MAC, the way out, and the DNS servers.
public enum LocalNetwork {
    public struct Interface: Sendable, Equatable, Identifiable {
        public let name: String
        /// Wi-Fi, 以太网 and so on; nil for tunnels and the like.
        public let displayName: String?
        public var ipv4: [String] = []
        /// Global addresses only: link-local ones say nothing about reaching the internet.
        public var ipv6: [String] = []
        /// The MAC in use, which on Wi-Fi is often a private one made up per network; nil
        /// when the system keeps it from apps.
        public var mac: String?
        /// The system hid the MAC in use, as it does from apps without location access.
        public var macHidden = false
        /// The address burnt into the hardware, when the system gives one.
        public var hardwareMAC: String?

        public var id: String { name }
        public var isTunnel: Bool { NetworkCommandOutput.isTunnel(name) }

        public init(name: String, displayName: String?, ipv4: [String] = [], ipv6: [String] = [],
                    mac: String? = nil, hardwareMAC: String? = nil) {
            self.name = name
            self.displayName = displayName
            self.ipv4 = ipv4
            self.ipv6 = ipv6
            self.mac = mac
            self.hardwareMAC = hardwareMAC
        }
    }

    public struct Snapshot: Sendable, Equatable {
        /// The default route's interface first, then the rest by name.
        public var interfaces: [Interface]
        public var defaultInterface: String?
        public var gateway: String?
        public var nameServers: [String]

        public init(interfaces: [Interface], defaultInterface: String?, gateway: String?, nameServers: [String]) {
            self.interfaces = interfaces
            self.defaultInterface = defaultInterface
            self.gateway = gateway
            self.nameServers = nameServers
        }

        public var primary: Interface? { interfaces.first { $0.name == defaultInterface } }
        /// All traffic leaves by a tunnel: a VPN or a proxy in TUN mode.
        public var routesThroughTunnel: Bool { defaultInterface.map(NetworkCommandOutput.isTunnel) ?? false }
        public var hasIPv6: Bool { interfaces.contains { !$0.ipv6.isEmpty } }
    }

    public static func read() async -> Snapshot {
        async let route = NetworkProbes.route(to: "default")
        async let servers = NetworkProbes.nameServers()
        let found = interfaces()
        let (path, dns) = await (route, servers)
        let primary = path.result?.interface
        let sorted = found.sorted { a, b in
            if (a.name == primary) != (b.name == primary) { return a.name == primary }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return Snapshot(interfaces: sorted, defaultInterface: primary, gateway: path.result?.gateway, nameServers: dns)
    }

    /// Up interfaces with an IPv4 or global IPv6 address, loopback left out.
    static func interfaces() -> [Interface] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }
        var byName: [String: Interface] = [:]
        var macs: [String: String] = [:]
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            let flags = Int32(entry.ifa_flags)
            guard let address = entry.ifa_addr, flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: entry.ifa_name)
            switch Int32(address.pointee.sa_family) {
            case AF_LINK:
                if let mac = linkAddress(address) { macs[name] = mac }
            case AF_INET, AF_INET6:
                guard let text = numericHost(address) else { continue }
                var interface = byName[name] ?? Interface(name: name, displayName: nil)
                if address.pointee.sa_family == UInt8(AF_INET) {
                    interface.ipv4.append(text)
                } else if isGlobalIPv6(text) {
                    interface.ipv6.append(text)
                } else {
                    continue
                }
                byName[name] = interface
            default:
                continue
            }
        }
        let system = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        return byName.values.compactMap { found in
            guard !found.ipv4.isEmpty || !found.ipv6.isEmpty else { return nil }
            let match = system.first { SCNetworkInterfaceGetBSDName($0) as String? == found.name }
            var interface = Interface(name: found.name,
                                      displayName: match.flatMap { SCNetworkInterfaceGetLocalizedDisplayName($0) as String? },
                                      ipv4: found.ipv4, ipv6: found.ipv6,
                                      mac: macs[found.name] == hiddenMAC ? nil : macs[found.name])
            interface.macHidden = macs[found.name] == hiddenMAC
            interface.hardwareMAC = match.flatMap { SCNetworkInterfaceGetHardwareAddressString($0) as String? }
                .map { $0.lowercased() }
            return interface
        }
    }

    /// The enabled network service on `interface` as System Settings names it, which is
    /// what `networksetup` takes; nil when there is none, as for a VPN's tunnel.
    public static func serviceName(on interface: String) -> String? {
        guard let preferences = SCPreferencesCreate(nil, "AgentBell" as CFString, nil),
              let services = SCNetworkServiceCopyAll(preferences) as? [SCNetworkService] else { return nil }
        let match = services.first { service in
            SCNetworkServiceGetEnabled(service)
                && SCNetworkServiceGetInterface(service).flatMap { SCNetworkInterfaceGetBSDName($0) as String? } == interface
        }
        return match.flatMap { SCNetworkServiceGetName($0) as String? }
    }

    /// What macOS hands most apps, ifconfig run by them included, in place of the MAC
    /// in use.
    static let hiddenMAC = "02:00:00:00:00:00"

    /// A MAC whose locally administered bit is set was made up, as macOS does for its
    /// private Wi-Fi addresses, rather than burnt into the hardware.
    public static func isPrivateMAC(_ mac: String) -> Bool {
        guard let first = mac.split(separator: ":").first, let byte = UInt8(first, radix: 16) else { return false }
        return byte & 0x02 != 0
    }

    /// Not link-local (fe80::/10), unique-local (fc00::/7) or loopback.
    public static func isGlobalIPv6(_ text: String) -> Bool {
        let lower = text.lowercased()
        guard let head = lower.split(separator: ":", omittingEmptySubsequences: false).first,
              let value = UInt16(head, radix: 16) else { return false }
        return value & 0xffc0 != 0xfe80 && value & 0xfe00 != 0xfc00 && lower != "::1"
    }

    /// The six bytes after the interface's name in a `sockaddr_dl`, read from the
    /// structure in place: a long name runs past `sdl_data`'s declared 12 bytes.
    private static func linkAddress(_ address: UnsafePointer<sockaddr>) -> String? {
        let raw = UnsafeRawPointer(address)
        let link = raw.load(as: sockaddr_dl.self)
        guard link.sdl_alen == 6, let dataOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data) else { return nil }
        let start = dataOffset + Int(link.sdl_nlen)
        guard start + 6 <= Int(link.sdl_len) else { return nil }
        let bytes = (0..<6).map { raw.load(fromByteOffset: start + $0, as: UInt8.self) }
        guard bytes.contains(where: { $0 != 0 }) else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    private static func numericHost(_ address: UnsafePointer<sockaddr>) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0,
                          NI_NUMERICHOST) == 0 else { return nil }
        // A link-local IPv6 address carries its interface after a %.
        let text = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return text.split(separator: "%").first.map(String.init)
    }
}
