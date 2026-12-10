import BellSupport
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
    }

    /// One process and every port it listens on, so an app with five ports is one row.
    public struct Process: Sendable, Equatable, Identifiable {
        public let pid: Int32
        public let command: String
        public let ports: [UInt16]
        /// Some port is open to other machines, not only to this Mac.
        public let isExposed: Bool
        public let isDevelopment: Bool

        public var id: Int32 { pid }

        /// A port starting with the digits typed, or a name containing the text.
        public func matches(_ term: String) -> Bool {
            ports.contains { PortUsage.port($0, startsWith: term) } || command.localizedCaseInsensitiveContains(term)
        }
    }

    /// Groups listeners by process, ordered by each one's lowest port.
    public static func processes(_ listeners: [Listener], name: (Listener) -> String = \.command) -> [Process] {
        var order: [Int32] = []
        var byPID: [Int32: [Listener]] = [:]
        for listener in listeners {
            if byPID[listener.pid] == nil { order.append(listener.pid) }
            byPID[listener.pid, default: []].append(listener)
        }
        return order.compactMap { pid -> Process? in
            guard let own = byPID[pid], let first = own.first else { return nil }
            let command = name(first)
            let ports = Array(Set(own.map(\.port))).sorted()
            return Process(pid: pid, command: command, ports: ports,
                           isExposed: own.contains { !isLoopback($0.host) },
                           isDevelopment: isDevelopment(command: command, ports: ports))
        }
        .sorted { ($0.ports.first ?? 0, $0.pid) < ($1.ports.first ?? 0, $1.pid) }
    }

    /// `08080` is typed as 8080, so the typed digits are read as a number first.
    public static func port(_ port: UInt16, startsWith term: String) -> Bool {
        String(port).hasPrefix(UInt16(term).map(String.init) ?? term)
    }

    static func isLoopback(_ host: String) -> Bool {
        host.hasPrefix("127.") || host == "[::1]" || host == "localhost"
    }

    /// Servers, runtimes and databases a developer starts, by name.
    static let developmentCommands = [
        "node", "deno", "bun", "python", "ruby", "java", "go", "php", "dotnet", "beam.smp", "erl",
        "uvicorn", "gunicorn", "rails", "puma", "vite", "esbuild", "cargo", "docker", "com.docker",
        "colima", "qemu", "kubectl", "postgres", "mysqld", "mariadbd", "redis-server", "mongod",
        "nginx", "httpd", "caddy", "ollama",
    ]

    /// Ports dev servers and local databases usually take.
    static let developmentPorts: [ClosedRange<UInt16>] = [
        3000...3999, 4000...4000, 4173...4173, 4200...4200, 4321...4321, 5173...5199, 5432...5432,
        6379...6379, 8000...8999, 9000...9999, 27017...27017,
    ]

    /// Ports the system hands out when a program asks for any free one. Nobody types
    /// them in, so a process that only has these is not a server someone looks for.
    static let ephemeralPorts: ClosedRange<UInt16> = 49152...65535

    /// A guess: a process named like a dev tool, or one on a port dev servers use, with
    /// at least one port someone chose. The rest stays one click away, so a wrong guess
    /// hides nothing for good.
    public static func isDevelopment(command: String, ports: [UInt16]) -> Bool {
        guard ports.contains(where: { !ephemeralPorts.contains($0) }) else { return false }
        let name = command.lowercased()
        if developmentCommands.contains(where: { name == $0 || name.hasPrefix($0 + "-") || name.hasPrefix($0 + ".") || name.hasPrefix($0 + "3") }) {
            return true
        }
        return ports.contains { port in developmentPorts.contains { $0.contains(port) } }
    }

    /// The name to show: lsof gives the executable's file name, which for tools installed
    /// as versioned binaries, like `~/.local/share/claude/versions/2.1.339`, is a version
    /// number. Then the nearest folder that names the tool says more.
    public static func displayName(command: String, path: String?) -> String {
        guard isVersion(command), let path else { return command }
        let folders = path.split(separator: "/").dropLast().reversed()
        let skipped: Set<String> = ["versions", "version", "bin", "libexec", "current"]
        return folders.first { !isVersion(String($0)) && !skipped.contains($0.lowercased()) }.map(String.init) ?? command
    }

    static func isVersion(_ text: String) -> Bool {
        text.split(separator: ".", omittingEmptySubsequences: false).count > 1
            && text.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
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
