import Foundation

/// The network page's checks, from this Mac outwards, and the one-sentence answer drawn
/// from them: the first layer that fails is where the problem is.
public enum NetworkDiagnosis {
    public enum Layer: String, CaseIterable, Sendable, Identifiable {
        case local, gateway, dns, route, ping, port

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .local: "本机"
            case .gateway: "网关"
            case .dns: "DNS"
            case .route: "路由"
            case .ping: "主机"
            case .port: "端口"
            }
        }
    }

    public enum Status: Sendable, Equatable {
        case pending, running, passed, warning, failed, skipped
    }

    public struct Step: Sendable, Equatable, Identifiable {
        public let layer: Layer
        public var status: Status
        /// One line: what was found, or why it failed.
        public var summary: String
        /// The command that checks the same thing in a terminal.
        public var command: String?
        /// The command's own output, or other detail worth reading when it fails.
        public var detail: String?

        public var id: Layer { layer }

        public init(layer: Layer, status: Status = .pending, summary: String = "", command: String? = nil, detail: String? = nil) {
            self.layer = layer
            self.status = status
            self.summary = summary
            self.command = command
            self.detail = detail
        }
    }

    /// What the probes found, as plain facts for `conclusion`.
    public struct Findings: Sendable, Equatable {
        public enum PortResult: Sendable, Equatable {
            case notChecked, open(milliseconds: Int), refused, timedOut, failed(String)
        }

        public var target: NetworkTarget
        public var online = true
        /// This Mac's IPv4 addresses, loopback left out.
        public var localAddresses: [String] = []
        public var resolved: [String] = []
        public var dnsFailed = false
        /// A public server that resolved the name when the system could not.
        public var publicDNS: DNSLookup.Result?
        public var nameServers: [String] = []
        public var routeInterface: String?
        public var hasTunnel = false
        public var pingLoss: Int?
        public var pingAverage: Double?
        public var port = PortResult.notChecked

        public init(target: NetworkTarget) {
            self.target = target
        }

        /// The address the later checks use.
        public var address: String? { target.isIPAddress ? target.host : resolved.first }
    }

    /// What the check found, said in two parts: the headline says where it stops, the
    /// notes what that likely means and what to try next.
    public struct Conclusion: Sendable, Equatable {
        public let headline: String
        public let notes: [String]

        public init(headline: String, notes: [String] = []) {
            self.headline = headline
            self.notes = notes
        }

        /// Both parts as one sentence, for VoiceOver and tests.
        public var text: String { ([headline] + notes).joined(separator: "。") }
    }

    public static func conclusion(_ f: Findings) -> Conclusion {
        let target = f.target.label
        let port = f.target.port ?? 0
        guard f.online else { return Conclusion(headline: "这台 Mac 没连上网络", notes: ["检查 Wi-Fi 或网线"]) }
        if f.dnsFailed {
            let servers = f.nameServers.isEmpty ? "" : "（DNS 服务器 \(f.nameServers.joined(separator: "、"))）"
            if let hit = f.publicDNS {
                let shown = hit.answer.addresses.prefix(2).joined(separator: "、")
                return Conclusion(headline: "本机的 DNS\(servers)解析不出 \(f.target.host)，公共 DNS 能解析",
                                  notes: ["\(hit.server.name) \(hit.server.address) 解析到 \(shown)",
                                          "问题在本机设置的 DNS 服务器，换成公共 DNS 就能用；「DNS 对比」卡片有换 DNS 的命令"])
            }
            return Conclusion(headline: "域名 \(f.target.host) 解析不出来\(servers)",
                              notes: ["拼写没错的话，可能是内网域名，要先连 VPN"])
        }
        let headline: String
        var notes: [String] = []
        let pingOK = (f.pingLoss ?? 100) < 100
        switch f.port {
        case .open(let ms):
            if pingOK {
                headline = "一切正常，从这台 Mac 到 \(target) 是通的"
                notes.append("建立连接用了 \(ms) 毫秒")
            } else {
                headline = "端口 \(port) 能连上，服务正常"
                notes.append("主机不回 ping，可以忽略")
            }
            if let loss = f.pingLoss, (1..<100).contains(loss) {
                notes.append("不过 ping 丢包 \(loss)%，网络不太稳")
            }
        case .refused:
            headline = "主机在线，但端口 \(port) 没有服务在监听"
            notes.append("检查服务有没有启动、端口号对不对")
        case .timedOut:
            if pingOK {
                headline = "主机能 ping 通，但端口 \(port) 连接超时"
                notes.append("多半被防火墙或安全组拦了")
            } else {
                headline = "主机 ping 不通，端口 \(port) 也连不上"
                notes.append("主机可能不在线，或者整个被防火墙挡了")
            }
        case .failed(let reason):
            headline = "端口 \(port) 连接失败"
            notes.append(reason)
        case .notChecked:
            if let average = f.pingAverage, pingOK {
                headline = "主机能 ping 通，平均 \(milliseconds(average))"
                notes.append("要确认服务可用，填上端口再查一次")
            } else {
                headline = "主机 ping 不通"
                notes.append("很多服务器不回 ping，填上端口再查一次更准")
            }
        }
        let reached: Bool = if case .open = f.port { true } else { f.port == .notChecked && pingOK }
        if !reached, let address = f.address, IPAddress.isPrivate(address), !f.hasTunnel,
           !f.localAddresses.contains(where: { IPAddress.sameSlash16(address, $0) }) {
            notes.append("目标是内网地址，这台 Mac 没连 VPN；如果是公司内网，先连 VPN 再试")
        }
        if let address = f.address, IPAddress.isFakeIP(address) {
            notes.append("注意：域名解析到 \(address)，被代理软件接管了，上面的结果是到代理的连通性")
        }
        return Conclusion(headline: headline, notes: notes)
    }

    public static func milliseconds(_ value: Double) -> String {
        value < 10 ? String(format: "%.1f 毫秒", value) : "\(Int(value.rounded())) 毫秒"
    }
}
