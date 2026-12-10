import BellSupport
import Darwin
import Foundation
import Network
import SystemConfiguration

/// The network page's probes. Commands run without a shell and with fixed paths; the
/// rest asks the system directly.
public enum NetworkProbes {
    public struct Interface: Sendable, Equatable {
        public let name: String
        public let address: String
    }

    /// Up interfaces with an IPv4 address, loopback left out.
    public static func interfaces() -> [Interface] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }
        var found: [Interface] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            let flags = Int32(entry.ifa_flags)
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let text = numericHost(address, length: socklen_t(address.pointee.sa_len)) else { continue }
            found.append(Interface(name: String(cString: entry.ifa_name), address: text))
        }
        return found
    }

    /// The system's name for an interface, such as Wi-Fi; nil for tunnels and the like.
    public static func displayName(of interface: String) -> String? {
        let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        let match = all.first { SCNetworkInterfaceGetBSDName($0) as String? == interface }
        return match.flatMap { SCNetworkInterfaceGetLocalizedDisplayName($0) as String? }
    }

    public enum Resolution: Sendable, Equatable {
        case addresses([String])
        case failed(String)
        case timedOut
    }

    /// The host's addresses as the system resolver gives them (VPN split DNS and the
    /// hosts file included), IPv4 first.
    public static func resolve(_ host: String, timeout: TimeInterval = 5) async -> Resolution {
        await firstOf(timeout: timeout, fallback: .timedOut) { finish in
            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo()
                hints.ai_family = AF_UNSPEC
                hints.ai_socktype = SOCK_STREAM
                var list: UnsafeMutablePointer<addrinfo>?
                let code = getaddrinfo(host, nil, &hints, &list)
                guard code == 0, let list else {
                    finish(.failed(code == EAI_NONAME ? "找不到这个域名" : String(cString: gai_strerror(code))))
                    return
                }
                defer { freeaddrinfo(list) }
                var v4: [String] = []
                var v6: [String] = []
                for entry in sequence(first: list, next: { $0.pointee.ai_next }) {
                    guard let address = entry.pointee.ai_addr,
                          let text = numericHost(address, length: entry.pointee.ai_addrlen) else { continue }
                    if entry.pointee.ai_family == AF_INET {
                        if !v4.contains(text) { v4.append(text) }
                    } else if !v6.contains(text) {
                        v6.append(text)
                    }
                }
                finish(v4.isEmpty && v6.isEmpty ? .failed("没有地址") : .addresses(v4 + v6))
            }
        }
    }

    public enum Connection: Sendable, Equatable {
        case open(milliseconds: Int)
        case refused
        case timedOut
        case failed(String)
    }

    /// A plain TCP connection, past any system proxy, as `nc -vz` makes it.
    public static func connect(host: String, port: UInt16, timeout: TimeInterval = 3) async -> Connection {
        let parameters = NWParameters.tcp
        parameters.preferNoProxies = true
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: parameters)
        let start = Date()
        let result: Connection = await firstOf(timeout: timeout, fallback: .timedOut) { finish in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(.open(milliseconds: Int(Date().timeIntervalSince(start) * 1000)))
                case .waiting(let error), .failed(let error):
                    if case .posix(let code) = error, code == .ECONNREFUSED {
                        finish(.refused)
                    } else if case .posix(let code) = error, code == .ETIMEDOUT {
                        finish(.timedOut)
                    } else {
                        finish(.failed(error.localizedDescription))
                    }
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
        }
        connection.cancel()
        return result
    }

    /// `ping` towards `address`: `count` packets 0.2 s apart, each given a second. An
    /// IPv6 address takes `ping6`, which has no per-reply or overall timeout options, so
    /// the process's own timeout ends it.
    public static func ping(_ address: String, count: Int) async -> (output: String, result: NetworkCommandOutput.Ping?) {
        let output = address.contains(":")
            ? await run("/sbin/ping6", ["-c", "\(count)", "-i", "0.2", address], timeout: TimeInterval(count + 3))
            : await run("/sbin/ping", ["-c", "\(count)", "-i", "0.2", "-W", "1000", "-t", "\(count + 2)", address],
                        timeout: TimeInterval(count + 4))
        return (output, NetworkCommandOutput.ping(output))
    }

    public static func route(to destination: String) async -> (output: String, result: NetworkCommandOutput.Route?) {
        let family = destination.contains(":") ? ["-inet6"] : []
        let output = await run("/sbin/route", ["-n", "get"] + family + [destination], timeout: 5)
        return (output, NetworkCommandOutput.route(output))
    }

    public static func nameServers() async -> [String] {
        NetworkCommandOutput.nameServers(await run("/usr/sbin/scutil", ["--dns"], timeout: 5))
    }

    /// Standard output and error together, as a terminal shows them; empty when the
    /// command could not run.
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval) async -> String {
        guard let output = try? await ProcessRunner.run(URL(fileURLWithPath: path), arguments: arguments, timeout: timeout)
        else { return "" }
        return (String(decoding: output.standardOutput, as: UTF8.self) + output.standardError)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func numericHost(_ address: UnsafePointer<sockaddr>, length: socklen_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, length, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The first value `start` hands to its callback, or `fallback` after `timeout`.
    /// Later values are dropped, so a callback may fire more than once.
    static func firstOf<T: Sendable>(timeout: TimeInterval, fallback: T,
                                     _ start: @escaping @Sendable (@escaping @Sendable (T) -> Void) -> Void) async -> T {
        let once = Once<T>()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            start { once.resume($0) }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.resume(fallback) }
        }
    }
}

private final class Once<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    var continuation: CheckedContinuation<T, Never>?

    func resume(_ value: T) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}
