import Foundation

/// Who listens on which TCP port, from `lsof`. Without root only the user's own
/// processes are visible, which is what "who took 8080" is about.
public enum PortUsage {
    public struct Listener: Sendable, Equatable, Identifiable {
        public let pid: Int32
        public let command: String
        public let user: String
        /// `*` for every interface, else the address it is bound to.
        public let host: String
        public let port: UInt16

        public var id: String { "\(pid)-\(host)-\(port)" }

        /// Where it can be reached from, in words.
        public var reach: String {
            switch host {
            case "*", "0.0.0.0", "[::]": "所有网卡，局域网能访问"
            case "127.0.0.1", "[::1]", "localhost": "仅本机"
            default: host
            }
        }
    }

    public static let command = "lsof -nP -iTCP -sTCP:LISTEN"

    /// `lsof -F pcLn` output: a `p` line starts each process, `c` and `L` name it, and
    /// each `n` line is one listening address. IPv4 and IPv6 sockets on the same
    /// wildcard are listed once.
    public static func parse(_ text: String) -> [Listener] {
        var listeners: [Listener] = []
        var pid: Int32?
        var name = ""
        var user = ""
        for line in text.split(whereSeparator: \.isNewline) {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p": pid = Int32(value); name = ""; user = ""
            case "c": name = value
            case "L": user = value
            case "n":
                guard let pid, let separator = value.lastIndex(of: ":"),
                      let port = UInt16(value[value.index(after: separator)...]) else { continue }
                let host = String(value[..<separator])
                let listener = Listener(pid: pid, command: name, user: user, host: host, port: port)
                let duplicate = listeners.contains { $0.pid == pid && $0.port == port && ($0.host == host || isWildcard($0.host) && isWildcard(host)) }
                if !duplicate { listeners.append(listener) }
            default:
                continue
            }
        }
        return listeners.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
    }

    static func isWildcard(_ host: String) -> Bool { host == "*" || host == "0.0.0.0" || host == "[::]" }

    public static func list() async -> Result<[Listener], ProcessRunnerError> {
        do {
            let output = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/sbin/lsof"),
                                                     arguments: ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcLn"], timeout: 10)
            // lsof exits 1 when nothing matches.
            return .success(parse(String(decoding: output.standardOutput, as: UTF8.self)))
        } catch let error as ProcessRunnerError {
            return .failure(error)
        } catch {
            return .failure(.launchFailed(error.localizedDescription))
        }
    }
}
