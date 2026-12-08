import Foundation

/// The parts of macOS's `ping`, `route` and `scutil` output the network page reads.
public enum NetworkCommandOutput {
    public struct Ping: Sendable, Equatable {
        public let sent: Int
        public let received: Int
        /// Nil when no reply came back.
        public let averageMilliseconds: Double?

        public var lossPercent: Int { sent == 0 ? 100 : Int((Double(sent - received) / Double(sent) * 100).rounded()) }
    }

    /// `5 packets transmitted, 4 packets received, 20.0% packet loss` and
    /// `round-trip min/avg/max/stddev = 1.0/2.5/4.0/0.8 ms`.
    public static func ping(_ text: String) -> Ping? {
        guard let line = text.split(whereSeparator: \.isNewline).first(where: { $0.contains("packets transmitted") })
        else { return nil }
        let numbers = line.split(separator: ",").compactMap { part in
            Int(part.trimmingCharacters(in: .whitespaces).split(separator: " ").first ?? "")
        }
        guard numbers.count >= 2 else { return nil }
        var average: Double?
        if let stats = text.split(whereSeparator: \.isNewline).first(where: { $0.contains("min/avg/max") }),
           let values = stats.split(separator: "=").last?.trimmingCharacters(in: .whitespaces).split(separator: "/"),
           values.count >= 2 {
            average = Double(values[1])
        }
        return Ping(sent: numbers[0], received: numbers[1], averageMilliseconds: average)
    }

    public struct Route: Sendable, Equatable {
        public let gateway: String?
        public let interface: String?
    }

    /// `route -n get <ip>`: `gateway: 192.168.1.1` and `interface: en0`. Nil when the
    /// system has no route there.
    public static func route(_ text: String) -> Route? {
        var fields: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: ":", maxSplits: 1)
            guard pair.count == 2 else { continue }
            fields[pair[0].trimmingCharacters(in: .whitespaces)] = pair[1].trimmingCharacters(in: .whitespaces)
        }
        guard let interface = fields["interface"] else { return nil }
        return Route(gateway: fields["gateway"], interface: interface)
    }

    /// The name servers of `scutil --dns`'s first resolver, the one used for names no
    /// other resolver claims; in order, without repeats.
    public static func nameServers(_ text: String) -> [String] {
        var servers: [String] = []
        var inFirst = false
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("resolver #") {
                if inFirst { break }
                inFirst = trimmed == "resolver #1"
            } else if inFirst, trimmed.hasPrefix("nameserver["), let value = trimmed.split(separator: ":", maxSplits: 1).last {
                let server = value.trimmingCharacters(in: .whitespaces)
                if !servers.contains(server) { servers.append(server) }
            }
        }
        return servers
    }

    /// A tunnel interface, as VPNs and proxy apps in TUN mode create.
    public static func isTunnel(_ interface: String) -> Bool {
        interface.hasPrefix("utun") || interface.hasPrefix("ipsec") || interface.hasPrefix("ppp")
    }
}
