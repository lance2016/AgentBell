import Foundation

/// What the network page checks: a host, and the port when one was given or the URL's
/// scheme implies one. Takes `host`, `host:port`, `[v6]:port` and URLs as pasted.
public struct NetworkTarget: Sendable, Equatable {
    public let host: String
    public let port: UInt16?

    public init(host: String, port: UInt16?) {
        self.host = host
        self.port = port
    }

    /// Nil when there is no host, or the port is not a number from 1 to 65535. A port
    /// typed separately wins over one in the text.
    public init?(_ input: String, port typedPort: String = "") {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        var host: String
        var port: UInt16?
        if text.contains("://") {
            guard let parts = URLComponents(string: text), let found = parts.host, !found.isEmpty else { return nil }
            // URLComponents keeps the brackets of an IPv6 host.
            host = found.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            port = parts.port.flatMap { UInt16(exactly: $0) } ?? Self.defaultPorts[parts.scheme?.lowercased() ?? ""]
        } else if text.hasPrefix("["), let close = text.firstIndex(of: "]") {
            host = String(text[text.index(after: text.startIndex)..<close])
            let rest = text[text.index(after: close)...]
            if rest.hasPrefix(":") {
                guard let value = Self.port(rest.dropFirst()) else { return nil }
                port = value
            }
        } else if text.filter({ $0 == ":" }).count == 1 {
            let pair = text.split(separator: ":", omittingEmptySubsequences: false)
            guard let value = Self.port(pair[1]) else { return nil }
            host = String(pair[0])
            port = value
        } else {
            // A bare IPv6 address, or a host with a path pasted after it.
            host = String(text.split(separator: "/", maxSplits: 1).first ?? "")
        }
        let typed = typedPort.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty {
            guard let value = Self.port(typed) else { return nil }
            port = value
        }
        guard !host.isEmpty else { return nil }
        self.host = host.lowercased()
        self.port = port
    }

    public var isIPAddress: Bool { IPAddress.isIPv4(host) || host.contains(":") }

    /// `host:port`, brackets around an IPv6 host.
    public var label: String {
        guard let port else { return host }
        return (host.contains(":") ? "[\(host)]" : host) + ":\(port)"
    }

    static let defaultPorts: [String: UInt16] = ["http": 80, "https": 443, "ws": 80, "wss": 443, "ssh": 22]

    static func port(_ text: some StringProtocol) -> UInt16? {
        guard let value = UInt16(text), value > 0 else { return nil }
        return value
    }
}

/// What an IPv4 address says about where it is.
public enum IPAddress {
    public static func isIPv4(_ text: String) -> Bool { octets(text) != nil }

    static func octets(_ text: String) -> [UInt8]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let values = parts.compactMap { $0.count <= 3 ? UInt8($0) : nil }
        return values.count == 4 ? values : nil
    }

    /// 10/8, 172.16/12 and 192.168/16: a LAN or a company network.
    public static func isPrivate(_ text: String) -> Bool {
        guard let o = octets(text) else { return false }
        return o[0] == 10 || (o[0] == 172 && (16...31).contains(o[1])) || (o[0] == 192 && o[1] == 168)
    }

    /// Both in one /16, as on one office network; a rough test, enough to tell a LAN
    /// address from one that needs the VPN.
    public static func sameSlash16(_ a: String, _ b: String) -> Bool {
        guard let x = octets(a), let y = octets(b) else { return false }
        return x[0] == y[0] && x[1] == y[1]
    }

    /// 198.18/15: the range proxy apps hand out in fake-IP mode, so a name resolving here
    /// is answered by the proxy, not by real DNS.
    public static func isFakeIP(_ text: String) -> Bool {
        guard let o = octets(text) else { return false }
        return o[0] == 198 && (o[1] == 18 || o[1] == 19)
    }
}
