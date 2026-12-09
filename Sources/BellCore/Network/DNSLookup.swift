import Foundation

/// One name asked of one DNS server with `dig`, past the system resolver, so the
/// servers can be compared: the one this Mac is set to and the well-known public ones.
public enum DNSLookup {
    public struct Server: Sendable, Equatable, Identifiable {
        public let name: String
        public let address: String

        public var id: String { address }

        public init(name: String, address: String) {
            self.name = name
            self.address = address
        }
    }

    /// Two in China and two abroad, so a server blocked from one side still leaves one.
    public static let publicServers = [
        Server(name: "阿里 DNS", address: "223.5.5.5"),
        Server(name: "腾讯 DNSPod", address: "119.29.29.29"),
        Server(name: "Cloudflare", address: "1.1.1.1"),
        Server(name: "Google", address: "8.8.8.8"),
    ]

    public enum Answer: Sendable, Equatable {
        case addresses([String])
        /// NXDOMAIN: the server says the name does not exist.
        case noSuchName
        /// The name exists but has no IPv4 address.
        case noAddress
        case timedOut
        /// SERVFAIL, REFUSED and the like, or dig could not run.
        case failed(String)

        public var addresses: [String] {
            if case .addresses(let found) = self { return found }
            return []
        }
    }

    public struct Result: Sendable, Equatable, Identifiable {
        public let server: Server
        public let answer: Answer
        public let command: String
        public let output: String

        public var id: String { server.address }

        public init(server: Server, answer: Answer, command: String, output: String) {
            self.server = server
            self.answer = answer
            self.command = command
            self.output = output
        }
    }

    /// The A record only, two seconds and one try: a server that is going to answer does.
    public static func query(_ host: String, server: Server) async -> Result {
        let arguments = ["@\(server.address)", host, "A", "+time=2", "+tries=1", "+noall", "+comments", "+answer"]
        let output = await NetworkProbes.run("/usr/bin/dig", arguments, timeout: 5)
        return Result(server: server, answer: parse(output),
                      command: "dig @\(server.address) \(host) A +short", output: output)
    }

    public static func query(_ host: String, servers: [Server]) async -> [Result] {
        await withTaskGroup(of: (Int, Result).self) { group in
            for (index, server) in servers.enumerated() {
                group.addTask { (index, await query(host, server: server)) }
            }
            var results: [(Int, Result)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// Reads `dig +noall +comments +answer`: the header's status and the answer's
    /// A and AAAA records, CNAMEs left out.
    public static func parse(_ output: String) -> Answer {
        if output.contains("timed out") || output.contains("no servers could be reached") { return .timedOut }
        guard let statusRange = output.range(of: "status: ") else {
            let last = output.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
            return .failed(last.isEmpty ? "dig 没有输出" : last)
        }
        let status = output[statusRange.upperBound...].prefix { $0.isLetter }
        switch status {
        case "NOERROR":
            var found: [String] = []
            for line in output.split(whereSeparator: \.isNewline) where !line.hasPrefix(";") {
                let fields = line.split(whereSeparator: \.isWhitespace)
                guard fields.count >= 5, fields[2] == "IN", fields[3] == "A" || fields[3] == "AAAA" else { continue }
                let address = String(fields[4])
                if !found.contains(address) { found.append(address) }
            }
            return found.isEmpty ? .noAddress : .addresses(found)
        case "NXDOMAIN":
            return .noSuchName
        default:
            return .failed(String(status))
        }
    }

    /// The addresses `/etc/hosts` gives the name, which win over every DNS server.
    public static func hostsEntries(for host: String, in text: String) -> [String] {
        let name = host.lowercased()
        var found: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let content = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let fields = content.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 2, fields.dropFirst().contains(where: { $0.lowercased() == name }) else { continue }
            let address = String(fields[0])
            if !found.contains(address) { found.append(address) }
        }
        return found
    }

    public static func hostsEntries(for host: String) -> [String] {
        let text = (try? String(contentsOfFile: "/etc/hosts", encoding: .utf8)) ?? ""
        return hostsEntries(for: host, in: text)
    }
}

/// The DNS 对比 card's run: the system resolver, then each server by itself, and one
/// sentence about where the answers part.
public enum DNSComparison {
    public struct Findings: Sendable, Equatable {
        public var host: String
        /// What the system resolver gave, as every app sees it.
        public var system: NetworkProbes.Resolution
        public var hosts: [String] = []
        /// The servers this Mac is set to use.
        public var configured: [DNSLookup.Result] = []
        public var publicResults: [DNSLookup.Result] = []

        public init(host: String, system: NetworkProbes.Resolution, hosts: [String] = [],
                    configured: [DNSLookup.Result] = [], publicResults: [DNSLookup.Result] = []) {
            self.host = host
            self.system = system
            self.hosts = hosts
            self.configured = configured
            self.publicResults = publicResults
        }
    }

    public static func run(_ host: String) async -> Findings {
        async let system = NetworkProbes.resolve(host)
        async let configuredServers = NetworkProbes.nameServers()
        async let publicResults = DNSLookup.query(host, servers: DNSLookup.publicServers)
        let publicAddresses = Set(DNSLookup.publicServers.map(\.address))
        let configured = await configuredServers
            .filter { !publicAddresses.contains($0) }
            .map { DNSLookup.Server(name: "本机设置", address: $0) }
        return Findings(host: host, system: await system, hosts: DNSLookup.hostsEntries(for: host),
                        configured: await DNSLookup.query(host, servers: configured),
                        publicResults: await publicResults)
    }

    public enum Tone: Sendable, Equatable {
        case fine, notice, problem
    }

    public struct Verdict: Sendable, Equatable {
        public let tone: Tone
        public let headline: String
        public let notes: [String]
        /// The public servers worth switching to, when the configured ones fail.
        public let suggestsSwitch: Bool
        /// The system's cache is the likely culprit: its flush command is worth offering.
        public let flushesCache: Bool

        public init(tone: Tone, headline: String, notes: [String] = [], suggestsSwitch: Bool = false,
                    flushesCache: Bool = false) {
            self.tone = tone
            self.headline = headline
            self.notes = notes
            self.suggestsSwitch = suggestsSwitch
            self.flushesCache = flushesCache
        }
    }

    public static func verdict(_ f: Findings) -> Verdict {
        let systemAddresses: [String] = if case .addresses(let found) = f.system { found } else { [] }
        let publicHit = f.publicResults.first { !$0.answer.addresses.isEmpty }
        let configuredNames = f.configured.map(\.server.address).joined(separator: "、")
        let configuredLabel = configuredNames.isEmpty ? "本机设置的 DNS" : "本机设置的 DNS（\(configuredNames)）"

        if systemAddresses.isEmpty {
            if let answered = f.configured.first(where: { !$0.answer.addresses.isEmpty }) {
                return Verdict(tone: .notice, headline: "系统解析失败，但本机的 DNS 服务器能解析",
                               notes: ["\(answered.server.address) 解析到 \(answered.answer.addresses.prefix(2).joined(separator: "、"))",
                                       "可能是系统的 DNS 缓存旧了，或刚连上 VPN 还没生效；过一会儿再试，或在终端运行下面的命令清缓存"],
                               flushesCache: true)
            }
            if let hit = publicHit {
                let shown = hit.answer.addresses.prefix(2).joined(separator: "、")
                var notes = ["\(hit.server.name) \(hit.server.address) 能解析到 \(shown)"]
                if f.configured.contains(where: { $0.answer == .noSuchName }) {
                    notes.append("本机的 DNS 说这个域名不存在，可能被它屏蔽了，或它的记录过期了")
                } else if !f.configured.isEmpty, f.configured.allSatisfy({ $0.answer == .timedOut }) {
                    notes.append("本机的 DNS 服务器没有回应，可能已经坏了或连不上")
                }
                notes.append("可以把 DNS 换成公共 DNS 试试，命令在下面")
                return Verdict(tone: .problem, headline: "\(configuredLabel)解析不出 \(f.host)，换公共 DNS 能解析",
                               notes: notes, suggestsSwitch: true)
            }
            let all = f.configured + f.publicResults
            if !all.isEmpty, all.allSatisfy({ $0.answer == .noSuchName }) {
                return Verdict(tone: .problem, headline: "所有 DNS 都说 \(f.host) 不存在",
                               notes: ["检查一下拼写；如果是公司内网域名，要先连上 VPN"])
            }
            if !all.isEmpty, all.allSatisfy({ $0.answer == .timedOut }) {
                return Verdict(tone: .problem, headline: "所有 DNS 服务器都没有回应",
                               notes: ["网络可能没通，或者 DNS 用的 53 端口被拦了"])
            }
            return Verdict(tone: .problem, headline: "哪个 DNS 都解析不出 \(f.host)")
        }

        var notes: [String] = []
        if !f.hosts.isEmpty {
            notes.append("这个域名写在 /etc/hosts 里（\(f.hosts.joined(separator: "、"))），系统直接用它，不问 DNS")
        }
        if systemAddresses.contains(where: IPAddress.isFakeIP) {
            notes.insert("系统解析到 \(systemAddresses[0]) 是代理软件的假地址（fake-IP），真实地址看公共 DNS 的结果", at: 0)
            return Verdict(tone: .notice, headline: "系统 DNS 被代理软件接管了", notes: notes)
        }
        if f.publicResults.contains(where: { $0.answer.addresses.contains(where: IPAddress.isFakeIP) }) {
            notes.append("公共 DNS 也返回假地址：代理软件在 TUN 模式下拦下了所有 DNS 查询，这里的对比不准")
            return Verdict(tone: .notice, headline: "DNS 查询被代理软件拦截了", notes: notes)
        }
        guard let hit = publicHit else {
            let allMissing = !f.publicResults.isEmpty && f.publicResults.allSatisfy { $0.answer == .noSuchName }
            return Verdict(tone: .fine, headline: "只有本机设置的 DNS 能解析 \(f.host)",
                           notes: notes + [allMissing ? "公共 DNS 查不到它，这是内网域名，正常"
                                                      : "公共 DNS 都没有结果（可能被公司网络拦了），不影响使用"])
        }
        let systemPrivate = systemAddresses.contains(where: IPAddress.isPrivate)
        let publicPrivate = hit.answer.addresses.contains(where: IPAddress.isPrivate)
        if systemPrivate && !publicPrivate {
            notes.insert("公网上它是 \(hit.answer.addresses[0])", at: 0)
            return Verdict(tone: .notice, headline: "本机把 \(f.host) 解析到了内网地址 \(systemAddresses[0])",
                           notes: notes + (f.hosts.isEmpty ? ["多半是公司 DNS 给的内网入口，在公司网络里通常是对的"] : []))
        }
        if Set(systemAddresses).isDisjoint(with: f.publicResults.flatMap(\.answer.addresses)) {
            return Verdict(tone: .fine, headline: "都能解析，各家给的地址不同",
                           notes: notes + ["大网站用 CDN 按位置分配地址，结果不同很常见；连不上时再看连通性检查"])
        }
        return Verdict(tone: .fine, headline: "都能解析，DNS 没有问题", notes: notes)
    }

    public static let flushCommand = "sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder"

    /// The lines that point the default interface's service at two public servers, and
    /// the line that puts it back. The service is named as System Settings shows it.
    public static func switchCommands(service: String) -> (set: String, undo: String) {
        let quoted = service.contains(" ") ? "\"\(service)\"" : service
        return ("networksetup -setdnsservers \(quoted) 223.5.5.5 119.29.29.29",
                "networksetup -setdnsservers \(quoted) empty")
    }
}
