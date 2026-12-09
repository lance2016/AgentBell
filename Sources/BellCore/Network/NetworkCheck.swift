import Foundation

/// One run of the network page's checks: each layer reports as soon as it is known, and
/// the findings at the end give the conclusion. A layer that cannot run because an
/// earlier one failed is reported as skipped, never left spinning.
public enum NetworkCheck {
    public typealias Step = NetworkDiagnosis.Step
    public typealias Report = @MainActor @Sendable (Step) -> Void

    public static func run(_ target: NetworkTarget, report: Report) async -> NetworkDiagnosis.Findings {
        var findings = NetworkDiagnosis.Findings(target: target)

        // Local network and the default route.
        await report(Step(layer: .local, status: .running))
        let interfaces = NetworkProbes.interfaces()
        let defaultRoute = await NetworkProbes.route(to: "default")
        findings.localAddresses = interfaces.map(\.address)
        let tunnels = interfaces.filter { NetworkCommandOutput.isTunnel($0.name) }
        findings.hasTunnel = !tunnels.isEmpty
        guard let route = defaultRoute.result, let interface = route.interface,
              let local = interfaces.first(where: { $0.name == interface }) ?? interfaces.first else {
            findings.online = false
            await report(Step(layer: .local, status: .failed, summary: "没有可用的网络连接",
                              command: "route -n get default", detail: defaultRoute.output))
            for layer in NetworkDiagnosis.Layer.allCases.dropFirst() {
                await report(Step(layer: layer, status: .skipped, summary: "本机没联网，跳过"))
            }
            return findings
        }
        let kind = NetworkProbes.displayName(of: local.name).map { "\($0) " } ?? ""
        var localSummary = "\(kind)\(local.name)，IP \(local.address)"
        if !tunnels.isEmpty {
            localSummary += "；隧道网卡 " + tunnels.map { "\($0.name) \($0.address)" }.joined(separator: "、")
        }
        await report(Step(layer: .local, status: .passed, summary: localSummary,
                          command: "route -n get default", detail: defaultRoute.output))

        // The gateway, alongside DNS: neither waits for the other.
        async let gateway = checkGateway(route.gateway)
        await report(Step(layer: .gateway, status: .running))
        await report(Step(layer: .dns, status: .running))
        let dns = await resolve(target, findings: &findings)
        await report(gateway)
        await report(dns)

        guard let address = findings.address else {
            for layer in [NetworkDiagnosis.Layer.route, .ping, .port] {
                await report(Step(layer: layer, status: .skipped, summary: "域名没解析出来，跳过"))
            }
            return findings
        }

        // Which interface the traffic leaves by.
        await report(Step(layer: .route, status: .running))
        let path = await NetworkProbes.route(to: address)
        findings.routeInterface = path.result?.interface
        await report(routeStep(path, address: address))

        // Ping and the port together.
        await report(Step(layer: .ping, status: .running))
        if target.port != nil { await report(Step(layer: .port, status: .running)) }
        async let ping = NetworkProbes.ping(address, count: 4)
        async let connection = connect(address, target.port)
        let (pinged, connected) = await (ping, connection)
        findings.pingLoss = pinged.result?.lossPercent ?? 100
        findings.pingAverage = pinged.result?.averageMilliseconds
        findings.port = connected.result
        await report(pingStep(pinged, address: address, portGiven: target.port != nil))
        await report(connected.step)
        return findings
    }

    private static func checkGateway(_ gateway: String?) async -> Step {
        guard let gateway, IPAddress.isIPv4(gateway) else {
            return Step(layer: .gateway, status: .skipped, summary: "默认路由没有网关（可能整个走了 VPN）")
        }
        let (output, ping) = await NetworkProbes.ping(gateway, count: 3)
        let command = "ping -c 3 \(gateway)"
        guard let ping, ping.received > 0 else {
            return Step(layer: .gateway, status: .warning, summary: "网关 \(gateway) 不回 ping（有的路由器关了 ping）",
                        command: command, detail: output)
        }
        let average = ping.averageMilliseconds.map(NetworkDiagnosis.milliseconds) ?? "-"
        return Step(layer: .gateway, status: ping.lossPercent == 0 ? .passed : .warning,
                    summary: "网关 \(gateway)，平均 \(average)" + (ping.lossPercent == 0 ? "" : "，丢包 \(ping.lossPercent)%"),
                    command: command, detail: output)
    }

    private static func resolve(_ target: NetworkTarget, findings: inout NetworkDiagnosis.Findings) async -> Step {
        let command = "dscacheutil -q host -a name \(target.host)"
        if target.isIPAddress {
            return Step(layer: .dns, status: .skipped, summary: "目标就是 IP 地址，不用解析")
        }
        let start = Date()
        async let servers = NetworkProbes.nameServers()
        let resolution = await NetworkProbes.resolve(target.host)
        let elapsed = Date().timeIntervalSince(start) * 1000
        findings.nameServers = await servers
        let serverNote = findings.nameServers.isEmpty ? "" : "DNS 服务器 " + findings.nameServers.joined(separator: "、")
        switch resolution {
        case .addresses(let addresses):
            findings.resolved = addresses
            let shown = addresses.prefix(3).joined(separator: "、") + (addresses.count > 3 ? " 等" : "")
            let fake = addresses.first.map(IPAddress.isFakeIP) ?? false
            return Step(layer: .dns, status: fake ? .warning : .passed,
                        summary: "解析到 \(shown)，用了 \(NetworkDiagnosis.milliseconds(elapsed))"
                            + (fake ? "；这是代理软件的假地址（fake-IP）" : ""),
                        command: command, detail: serverNote.isEmpty ? nil : serverNote)
        case .failed(let reason):
            return await dnsFailed("解析失败：\(reason)", target: target, command: command, serverNote: serverNote,
                                   findings: &findings)
        case .timedOut:
            return await dnsFailed("5 秒内没有解析结果", target: target, command: command, serverNote: serverNote,
                                   findings: &findings)
        }
    }

    /// The system could not resolve the name: two public servers, one in China and one
    /// abroad, are asked whether they can, which tells a broken DNS server from a name
    /// that does not exist.
    private static func dnsFailed(_ summary: String, target: NetworkTarget, command: String, serverNote: String,
                                  findings: inout NetworkDiagnosis.Findings) async -> Step {
        findings.dnsFailed = true
        let servers = DNSLookup.publicServers.filter { $0.address == "223.5.5.5" || $0.address == "1.1.1.1" }
        let results = await DNSLookup.query(target.host, servers: servers)
        findings.publicDNS = results.first { !$0.answer.addresses.isEmpty }
        var line = summary
        if let hit = findings.publicDNS {
            line += "；公共 DNS \(hit.server.address) 能解析到 \(hit.answer.addresses.prefix(2).joined(separator: "、"))"
        }
        let outputs = results.map { "$ \($0.command)\n\($0.output)" }
        let detail = ([serverNote].filter { !$0.isEmpty } + outputs).joined(separator: "\n\n")
        return Step(layer: .dns, status: .failed, summary: line, command: command, detail: detail.isEmpty ? nil : detail)
    }

    private static func routeStep(_ path: (output: String, result: NetworkCommandOutput.Route?), address: String) -> Step {
        let command = "route -n get " + (address.contains(":") ? "-inet6 " : "") + address
        guard let route = path.result, let interface = route.interface else {
            return Step(layer: .route, status: .failed, summary: "系统里没有到 \(address) 的路由",
                        command: command, detail: path.output)
        }
        let via = route.gateway.map { "，经 \($0)" } ?? ""
        let summary = NetworkCommandOutput.isTunnel(interface)
            ? "从隧道网卡 \(interface) 出去\(via)（VPN 或代理的 TUN 模式）"
            : "从 \(interface) 出去\(via)"
        return Step(layer: .route, status: .passed, summary: summary, command: command, detail: path.output)
    }

    private static func pingStep(_ pinged: (output: String, result: NetworkCommandOutput.Ping?),
                                 address: String, portGiven: Bool) -> Step {
        let command = (address.contains(":") ? "ping6" : "ping") + " -c 4 \(address)"
        guard let ping = pinged.result, ping.received > 0 else {
            return Step(layer: .ping, status: portGiven ? .warning : .failed,
                        summary: portGiven ? "不回 ping（很多服务器禁 ping，以端口结果为准）" : "ping 不通，4 个包都没有回应",
                        command: command, detail: pinged.output)
        }
        let average = ping.averageMilliseconds.map(NetworkDiagnosis.milliseconds) ?? "-"
        let loss = ping.lossPercent == 0 ? "没有丢包" : "丢包 \(ping.lossPercent)%"
        return Step(layer: .ping, status: ping.lossPercent == 0 ? .passed : .warning,
                    summary: "平均 \(average)，\(loss)", command: command, detail: pinged.output)
    }

    private static func connect(_ address: String, _ port: UInt16?) async
        -> (result: NetworkDiagnosis.Findings.PortResult, step: Step) {
        guard let port else {
            return (.notChecked, Step(layer: .port, status: .skipped, summary: "没填端口"))
        }
        let command = "nc -vz -w 3 \(address) \(port)"
        switch await NetworkProbes.connect(host: address, port: port) {
        case .open(let ms):
            return (.open(milliseconds: ms), Step(layer: .port, status: .passed,
                                                  summary: "端口 \(port) 能连上，用了 \(ms) 毫秒", command: command))
        case .refused:
            return (.refused, Step(layer: .port, status: .failed,
                                   summary: "端口 \(port) 拒绝连接：主机在线，但没有服务在监听", command: command))
        case .timedOut:
            return (.timedOut, Step(layer: .port, status: .failed,
                                    summary: "端口 \(port) 3 秒没有响应", command: command))
        case .failed(let reason):
            return (.failed(reason), Step(layer: .port, status: .failed,
                                          summary: "端口 \(port) 连接失败：\(reason)", command: command))
        }
    }
}
