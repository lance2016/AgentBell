import BellCore
import Darwin
import Foundation
import Testing

struct NetworkTargetTests {
    @Test(arguments: [
        ("10.0.0.5", "10.0.0.5", nil),
        ("10.0.0.5:8080", "10.0.0.5", 8080),
        ("Git.Example.com", "git.example.com", nil),
        ("https://git.example.com/group/repo", "git.example.com", 443),
        ("http://git.example.com:8080/x", "git.example.com", 8080),
        ("ssh://git@git.example.com", "git.example.com", 22),
        ("[2001:db8::1]:443", "2001:db8::1", 443),
        ("https://[2001:db8::1]:8443/x", "2001:db8::1", 8443),
        ("2001:db8::1", "2001:db8::1", nil),
        ("git.example.com/path", "git.example.com", nil),
    ] as [(String, String, UInt16?)])
    func readsWhatIsPasted(input: String, host: String, port: UInt16?) throws {
        let target = try #require(NetworkTarget(input))
        #expect(target.host == host)
        #expect(target.port == port)
    }

    @Test func aTypedPortWins() throws {
        #expect(try #require(NetworkTarget("https://git.example.com", port: "8443")).port == 8443)
        #expect(NetworkTarget("git.example.com", port: "99999") == nil)
    }

    @Test(arguments: ["", "  ", "a b", "host:0", "host:http", "https://"])
    func refusesWhatIsNotATarget(input: String) {
        #expect(NetworkTarget(input) == nil)
    }

    @Test func labelsBracketIPv6() {
        #expect(NetworkTarget(host: "2001:db8::1", port: 443).label == "[2001:db8::1]:443")
        #expect(NetworkTarget(host: "10.0.0.5", port: nil).label == "10.0.0.5")
    }

    @Test func classifiesAddresses() {
        #expect(IPAddress.isPrivate("10.1.2.3") && IPAddress.isPrivate("172.20.0.1") && IPAddress.isPrivate("192.168.1.1"))
        #expect(!IPAddress.isPrivate("172.32.0.1") && !IPAddress.isPrivate("8.8.8.8"))
        #expect(IPAddress.isFakeIP("198.18.0.12") && IPAddress.isFakeIP("198.19.255.1") && !IPAddress.isFakeIP("198.20.0.1"))
        #expect(IPAddress.sameSlash16("10.20.1.1", "10.20.200.3") && !IPAddress.sameSlash16("10.20.1.1", "10.21.1.1"))
    }
}

struct NetworkCommandOutputTests {
    @Test func readsPingSummary() throws {
        let text = """
        PING 10.0.0.1 (10.0.0.1): 56 data bytes
        64 bytes from 10.0.0.1: icmp_seq=0 ttl=64 time=2.1 ms

        --- 10.0.0.1 ping statistics ---
        4 packets transmitted, 3 packets received, 25.0% packet loss
        round-trip min/avg/max/stddev = 1.000/2.500/4.000/0.800 ms
        """
        let ping = try #require(NetworkCommandOutput.ping(text))
        #expect(ping.sent == 4 && ping.received == 3)
        #expect(ping.lossPercent == 25)
        #expect(ping.averageMilliseconds == 2.5)
    }

    @Test func readsAPingWithNoReplies() throws {
        let ping = try #require(NetworkCommandOutput.ping("4 packets transmitted, 0 packets received, 100.0% packet loss"))
        #expect(ping.lossPercent == 100 && ping.averageMilliseconds == nil)
        #expect(NetworkCommandOutput.ping("ping: cannot resolve x: Unknown host") == nil)
    }

    @Test func readsRoute() {
        let text = """
           route to: default
        destination: default
               mask: default
            gateway: 192.168.1.1
          interface: en0
              flags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>
        """
        let route = NetworkCommandOutput.route(text)
        #expect(route?.gateway == "192.168.1.1" && route?.interface == "en0")
        #expect(NetworkCommandOutput.route("route: writing to routing socket: not in table") == nil)
    }

    @Test func readsTheFirstResolversNameServers() {
        let text = """
        DNS configuration

        resolver #1
          nameserver[0] : 10.0.0.53
          nameserver[1] : 223.5.5.5
          flags    : Request A records

        resolver #2
          domain   : local
          nameserver[0] : 10.9.9.9
        """
        #expect(NetworkCommandOutput.nameServers(text) == ["10.0.0.53", "223.5.5.5"])
    }

    @Test func knowsTunnels() {
        #expect(NetworkCommandOutput.isTunnel("utun4") && NetworkCommandOutput.isTunnel("ppp0"))
        #expect(!NetworkCommandOutput.isTunnel("en0"))
    }
}

struct NetworkConclusionTests {
    static func findings(_ input: String, _ change: (inout NetworkDiagnosis.Findings) -> Void) -> NetworkDiagnosis.Findings {
        var findings = NetworkDiagnosis.Findings(target: NetworkTarget(input)!)
        findings.localAddresses = ["192.168.1.20"]
        change(&findings)
        return findings
    }

    static func text(_ input: String, _ change: (inout NetworkDiagnosis.Findings) -> Void) -> String {
        NetworkDiagnosis.conclusion(findings(input, change)).text
    }

    @Test func offlineComesFirst() {
        let text = Self.text("git.example.com") { $0.online = false }
        #expect(text.hasPrefix("这台 Mac 没连上网络"))
    }

    @Test func dnsFailureNamesTheServers() {
        let text = Self.text("git.example.com") {
            $0.dnsFailed = true
            $0.nameServers = ["10.0.0.53"]
        }
        #expect(text.contains("解析不出来") && text.contains("10.0.0.53") && text.contains("VPN"))
    }

    @Test func portResultsTellWhereItStops() {
        let refused = Self.text("192.168.1.5:8080") { $0.pingLoss = 0; $0.port = .refused }
        #expect(refused.hasPrefix("主机在线，但端口 8080 没有服务在监听"))
        let filtered = Self.text("192.168.1.5:8080") { $0.pingLoss = 0; $0.port = .timedOut }
        #expect(filtered.hasPrefix("主机能 ping 通，但端口 8080 连接超时"))
        let noPing = Self.text("192.168.1.5:443") { $0.pingLoss = 100; $0.port = .open(milliseconds: 9) }
        #expect(noPing.hasPrefix("端口 443 能连上") && noPing.contains("不回 ping"))
        let fine = Self.text("192.168.1.5:443") { $0.pingLoss = 0; $0.port = .open(milliseconds: 9) }
        #expect(fine == "一切正常，从这台 Mac 到 192.168.1.5:443 是通的。建立连接用了 9 毫秒")
        let shaky = Self.text("192.168.1.5:443") { $0.pingLoss = 50; $0.port = .open(milliseconds: 9) }
        #expect(shaky.hasSuffix("不过 ping 丢包 50%，网络不太稳"))
    }

    @Test func withoutAPortPingDecides() {
        let up = Self.text("192.168.1.5") { $0.pingLoss = 0; $0.pingAverage = 3.25 }
        #expect(up.hasPrefix("主机能 ping 通，平均 3.2 毫秒") || up.hasPrefix("主机能 ping 通，平均 3.3 毫秒"))
        let down = Self.text("192.168.1.5") { $0.pingLoss = 100 }
        #expect(down.hasPrefix("主机 ping 不通"))
    }

    @Test func anUnreachableCompanyAddressWithoutVPNSaysSo() {
        let far = Self.text("10.20.0.5:22") { $0.pingLoss = 100; $0.port = .timedOut }
        #expect(far.contains("没连 VPN"))
        let tunnel = Self.text("10.20.0.5:22") {
            $0.pingLoss = 100; $0.port = .timedOut; $0.hasTunnel = true
        }
        #expect(!tunnel.contains("VPN"))
        let sameLAN = Self.text("192.168.7.5:22") { $0.pingLoss = 100; $0.port = .timedOut }
        #expect(!sameLAN.contains("VPN"))
    }

    @Test func theHeadlineSaysWhereItStopsAndTheNotesWhatToDo() {
        let far = NetworkDiagnosis.conclusion(Self.findings("10.20.0.5:22") { $0.pingLoss = 100; $0.port = .timedOut })
        #expect(far.headline == "主机 ping 不通，端口 22 也连不上")
        #expect(far.notes == ["主机可能不在线，或者整个被防火墙挡了", "目标是内网地址，这台 Mac 没连 VPN；如果是公司内网，先连 VPN 再试"])
    }

    @Test func fakeIPIsPointedOut() {
        let text = Self.text("github.com:443") {
            $0.resolved = ["198.18.0.7"]; $0.pingLoss = 0; $0.port = .open(milliseconds: 1)
        }
        #expect(text.contains("被代理软件接管"))
    }
}

/// Real probes against this Mac only: nothing leaves the machine.
struct NetworkProbeTests {
    @Test func aClosedLocalPortIsRefused() async throws {
        let port = try Self.freePort()
        #expect(await NetworkProbes.connect(host: "127.0.0.1", port: port) == .refused)
    }

    @Test func aListeningLocalPortIsOpen() async throws {
        let (socket, port) = try Self.listen()
        defer { close(socket) }
        guard case .open = await NetworkProbes.connect(host: "127.0.0.1", port: port) else {
            Issue.record("expected the port to be open")
            return
        }
    }

    @Test func localhostResolves() async {
        guard case .addresses(let addresses) = await NetworkProbes.resolve("localhost") else {
            Issue.record("localhost did not resolve")
            return
        }
        #expect(addresses.contains("127.0.0.1") || addresses.contains("::1"))
    }

    @Test func pingsLoopback() async {
        let (_, ping) = await NetworkProbes.ping("127.0.0.1", count: 2)
        #expect(ping?.received == 2)
        let (_, ping6) = await NetworkProbes.ping("::1", count: 2)
        #expect(ping6?.received == 2)
        #expect(await NetworkProbes.route(to: "::1").result?.interface == "lo0")
    }

    /// A socket bound to a port the system picked, listening.
    static func listen() throws -> (Int32, UInt16) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                guard bind(fd, raw, length) == 0, Darwin.listen(fd, 1) == 0, getsockname(fd, raw, &length) == 0 else {
                    throw POSIXError(.EADDRINUSE)
                }
            }
        }
        return (fd, UInt16(bigEndian: address.sin_port))
    }

    /// A port nothing listens on: bound and released at once.
    static func freePort() throws -> UInt16 {
        let (fd, port) = try listen()
        close(fd)
        return port
    }
}

struct ProxyAuditTests {
    static let local = ProxyAudit.Endpoint(host: "127.0.0.1", port: 7890)
    static let sshDirect = "hostname github.com\nport 22\nproxycommand none\n"

    static func readings(_ change: (inout ProxyAudit.Readings) -> Void) -> ProxyAudit.Readings {
        var readings = ProxyAudit.Readings()
        readings.sshConfig = sshDirect
        change(&readings)
        return readings
    }

    func row(_ rows: [ProxyAudit.Row], _ tool: String) -> ProxyAudit.Row? { rows.first { $0.tool == tool } }

    @Test func readsTheSystemSettingsDictionary() {
        let system = ProxyAudit.SystemProxy(settings: [
            "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 7890,
            "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 7890,
            "SOCKSEnable": 0, "SOCKSProxy": "127.0.0.1", "SOCKSPort": 7891,
        ])
        #expect(system.https == Self.local && system.http == Self.local && system.socks == nil)
        #expect(system.endpoints == [Self.local])
        #expect(!ProxyAudit.SystemProxy(settings: [:]).isOn)
    }

    @Test func readsProxyURLs() {
        #expect(ProxyAudit.Endpoint(url: "http://127.0.0.1:7890") == Self.local)
        #expect(ProxyAudit.Endpoint(url: "127.0.0.1:7890") == Self.local)
        #expect(ProxyAudit.Endpoint(url: "socks5://proxy.example.com")?.port == 1080)
        #expect(ProxyAudit.Endpoint(url: "socks5://proxy.example.com")?.isSocks == true)
        #expect(ProxyAudit.Endpoint(url: "http://[::1]:7890")?.isLocal == true)
        #expect(ProxyAudit.Endpoint(url: "http://[::1]:7890")?.label == "[::1]:7890")
        #expect(ProxyAudit.Endpoint.display("http://user:secret@proxy.example.com:8080") == "http://proxy.example.com:8080")
        #expect(ProxyAudit.shellProxy(["http_proxy": "http://a.example.com:1", "https_proxy": "http://127.0.0.1:7890"]) == Self.local)
    }

    @Test func readsSSHAndNpm() {
        #expect(ProxyAudit.sshProxy(Self.sshDirect) == nil)
        #expect(ProxyAudit.sshProxy("hostname github.com\nproxycommand nc -X 5 -x 127.0.0.1:7890 %h %p\n") == "nc -X 5 -x 127.0.0.1:7890 %h %p")
        #expect(ProxyAudit.sshProxy("proxyjump bastion.example.com\n") == "bastion.example.com")
        #expect(ProxyAudit.npmProxy("registry=https://registry.example.com/\n; proxy=x\nproxy=http://127.0.0.1:7890\n") == "http://127.0.0.1:7890")
        #expect(ProxyAudit.npmProxy("registry=https://registry.example.com/") == nil)
        #expect(ProxyAudit.npmProxy("proxy=http://user:secret@proxy.example.com:8080") == "http://proxy.example.com:8080")
    }

    /// The case that started it: a proxy everywhere except SSH.
    @Test func sshBypassingTheProxyIsFlaggedWithAFix() throws {
        let rows = ProxyAudit.rows(Self.readings {
            $0.system = .init(http: Self.local, https: Self.local)
            $0.listening = [Self.local]
            $0.shellVariables = ["https_proxy": "http://127.0.0.1:7890"]
        })
        #expect(row(rows, "系统代理")?.route == .proxied)
        #expect(row(rows, "终端")?.route == .proxied)
        #expect(row(rows, "git（HTTPS）")?.route == .proxied)
        let ssh = try #require(row(rows, "git（SSH）"))
        #expect(ssh.route == .bypasses)
        #expect(ssh.fix == "Host github.com\n  ProxyCommand nc -X connect -x 127.0.0.1:7890 %h %p")
        #expect(ssh.fixNote != nil)
    }

    @Test func aMixedPortIsNamedOnce() {
        let mixed = ProxyAudit.Endpoint(host: "127.0.0.1", port: 7890, isSocks: true)
        let rows = ProxyAudit.rows(Self.readings { $0.system = .init(https: Self.local, socks: mixed); $0.listening = [Self.local, mixed] })
        #expect(row(rows, "系统代理")?.summary == "浏览器和大部分 app 走 127.0.0.1:7890")
    }

    @Test func theSummaryNamesTheToolsToLookAt() {
        let ssh = ProxyAudit.rows(Self.readings {
            $0.system = .init(http: Self.local, https: Self.local)
            $0.listening = [Self.local]
            $0.shellVariables = ["https_proxy": "http://127.0.0.1:7890"]
        })
        #expect(ProxyAudit.summary(ssh) == "git（SSH） 没走代理，其他走代理")
        let down = ProxyAudit.rows(Self.readings {
            $0.system = .init(https: Self.local)
            $0.shellVariables = ["https_proxy": "http://127.0.0.1:7890"]
        })
        #expect(ProxyAudit.summary(down).hasPrefix("系统代理、终端、git（HTTPS）、npm 的代理连不上"))
        #expect(ProxyAudit.summary(ProxyAudit.rows(Self.readings { _ in })) == "没开代理，都直连")
        let all = ProxyAudit.rows(Self.readings {
            $0.system = .init(https: Self.local)
            $0.listening = [Self.local]
            $0.shellVariables = ["https_proxy": "http://127.0.0.1:7890"]
            $0.sshConfig = "proxycommand nc -X 5 -x 127.0.0.1:7890 %h %p\n"
        })
        #expect(ProxyAudit.summary(all) == "都走代理")
        // A proxy in the terminal only: the system proxy row is direct, not proxied.
        let shellOnly = ProxyAudit.rows(Self.readings {
            $0.listening = [Self.local]
            $0.shellVariables = ["https_proxy": "http://127.0.0.1:7890"]
            $0.sshConfig = "proxycommand nc -X 5 -x 127.0.0.1:7890 %h %p\n"
        })
        #expect(ProxyAudit.summary(shellOnly) == "系统代理 直连，其他走代理")
        // Only npm has one: the rest are named as direct.
        let npmOnly = ProxyAudit.rows(Self.readings { $0.npmrc = "proxy=http://127.0.0.1:7890\n" })
        #expect(ProxyAudit.summary(npmOnly) == "系统代理、终端、git（HTTPS）、git（SSH） 直连，其他走代理")
    }

    @Test func aSocksPortIsPreferredForSSH() {
        let socks = ProxyAudit.Endpoint(host: "127.0.0.1", port: 7891)
        let rows = ProxyAudit.rows(Self.readings { $0.system = .init(https: Self.local, socks: socks); $0.listening = [Self.local, socks] })
        #expect(row(rows, "git（SSH）")?.fix == "Host github.com\n  ProxyCommand nc -X 5 -x 127.0.0.1:7891 %h %p")
    }

    @Test func aSocksOnlyTerminalGetsASocksSuggestion() {
        let rows = ProxyAudit.rows(Self.readings { $0.shellVariables = ["all_proxy": "socks5://127.0.0.1:1080"] })
        #expect(row(rows, "git（SSH）")?.fix == "Host github.com\n  ProxyCommand nc -X 5 -x 127.0.0.1:1080 %h %p")
    }

    @Test func gitProxyPasswordsAreNotShown() {
        let rows = ProxyAudit.rows(Self.readings { $0.gitHTTPProxy = "http://user:secret@proxy.example.com:8080" })
        #expect(row(rows, "git（HTTPS）")?.summary.contains("secret") == false)
    }

    @Test func aProxyNobodyListensOnIsBroken() {
        let rows = ProxyAudit.rows(Self.readings { $0.system = .init(https: Self.local) })
        #expect(row(rows, "系统代理")?.route == .broken)
    }

    @Test func noProxyAnywhereIsJustDirect() {
        let rows = ProxyAudit.rows(Self.readings { _ in })
        #expect(rows.allSatisfy { $0.route == .direct })
        #expect(rows.allSatisfy { $0.fix == nil })
    }

    @Test func terminalWithoutVariablesBypassesTheSystemProxy() {
        let rows = ProxyAudit.rows(Self.readings { $0.system = .init(https: Self.local); $0.listening = [Self.local] })
        #expect(row(rows, "终端")?.route == .bypasses)
        #expect(row(rows, "终端")?.fix == "export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890")
        #expect(row(rows, "git（HTTPS）")?.fix == "git config --global http.proxy http://127.0.0.1:7890")
    }

    @Test func gitsOwnSettingWins() {
        let rows = ProxyAudit.rows(Self.readings { $0.gitHTTPProxy = "http://proxy.example.com:8080" })
        #expect(row(rows, "git（HTTPS）")?.route == .proxied)
        #expect(row(rows, "git（HTTPS）")?.summary.contains("proxy.example.com:8080") == true)
    }

    @Test func speedVerdicts() {
        let slow = DownloadSpeed.Result.measured(bytesPerSecond: 100_000, firstByteMilliseconds: 900)
        let fast = DownloadSpeed.Result.measured(bytesPerSecond: 5_000_000, firstByteMilliseconds: 200)
        #expect(DownloadSpeed.verdict(direct: slow, proxied: fast)?.hasPrefix("走代理快得多") == true)
        #expect(DownloadSpeed.verdict(direct: fast, proxied: slow)?.hasPrefix("直连反而更快") == true)
        #expect(DownloadSpeed.verdict(direct: fast, proxied: fast)?.hasPrefix("两条路速度差不多") == true)
        #expect(DownloadSpeed.verdict(direct: .failed("x"), proxied: fast)?.hasPrefix("直连下不动") == true)
        #expect(DownloadSpeed.verdict(direct: nil, proxied: nil) == nil)
        #expect(DownloadSpeed.verdict(direct: fast, proxied: nil, autoConfig: true)?.contains("PAC") == true)
        #expect(DownloadSpeed.label(1_572_864) == "1.5 MB/s" && DownloadSpeed.label(348_160) == "340 KB/s")
    }
}

struct PortUsageTests {
    static let output = """
    p690
    cControlCenter
    Lzhangsan
    f10
    n*:7000
    f11
    n*:7000
    p878
    cpython3
    Lzhangsan
    f7
    n127.0.0.1:8080
    f8
    n[::1]:8080
    p901
    cnode
    Lzhangsan
    f20
    n*:3000
    """

    @Test func listsEachListenerOnceSortedByPort() {
        let listeners = PortUsage.parse(Self.output)
        #expect(listeners.map(\.port) == [3000, 7000, 8080, 8080])
        #expect(listeners[1].command == "ControlCenter" && listeners[1].pid == 690 && listeners[1].user == "zhangsan")
        #expect(listeners[2].host == "127.0.0.1" && listeners[3].host == "[::1]")
    }

    @Test func groupsPortsByProcess() {
        let more = Self.output + """

        p1424
        cWeChat
        Lzhangsan
        f30
        n127.0.0.1:14016
        f31
        n127.0.0.1:14013
        """
        var processes = PortUsage.processes(PortUsage.parse(more + """

        p950
        cdnsmasq
        Lzhangsan
        f5
        n127.0.0.2:53
        """))
        #expect(processes.map(\.command) == ["dnsmasq", "node", "ControlCenter", "python3", "WeChat"])
        #expect(!processes[0].isExposed)
        processes.removeFirst()
        let wechat = processes[3]
        #expect(wechat.ports == [14013, 14016] && !wechat.isExposed && !wechat.isDevelopment)
        #expect(processes[2].ports == [8080] && !processes[2].isExposed)
        #expect(processes[0].isExposed && processes[1].isExposed)
        #expect(wechat.matches("1401") && wechat.matches("wech") && !wechat.matches("8080"))
        #expect(processes[2].matches("08080"))
    }

    @Test func guessesWhichProcessesAreForDevelopment() {
        #expect(PortUsage.isDevelopment(command: "node", ports: [19876]))
        #expect(PortUsage.isDevelopment(command: "python3.12", ports: [1234]))
        #expect(PortUsage.isDevelopment(command: "redis-server", ports: [6380, 50123]))
        // Only ports the system picked: a helper, not a server someone looks for.
        #expect(!PortUsage.isDevelopment(command: "node", ports: [50123]))
        #expect(!PortUsage.isDevelopment(command: "claude", ports: [50274]))
        #expect(!PortUsage.isDevelopment(command: "wpscloudsvr", ports: [4709]))
        #expect(PortUsage.isDevelopment(command: "SomeApp", ports: [8080]))
        #expect(!PortUsage.isDevelopment(command: "ControlCenter", ports: [5000, 7000]))
        #expect(!PortUsage.isDevelopment(command: "goodnotes", ports: [1234]))
        #expect(!PortUsage.isDevelopment(command: "WeChat", ports: [14013]))
    }

    @Test func aVersionNamedBinaryIsNamedByItsFolder() {
        #expect(PortUsage.displayName(command: "2.1.339", path: "/Users/zhangsan/.local/share/claude/versions/2.1.339") == "claude")
        #expect(PortUsage.displayName(command: "2.1.339", path: nil) == "2.1.339")
        #expect(PortUsage.displayName(command: "node", path: "/opt/homebrew/bin/node") == "node")
        #expect(PortUsage.displayName(command: "v8", path: "/a/tool/v8") == "v8")
        #expect(PortUsage.displayName(command: "18.20.1", path: "/opt/node/18.20.1/bin/18.20.1") == "node")
    }

    @Test func emptyOutputIsNoListeners() {
        #expect(PortUsage.parse("").isEmpty)
    }

    @Test func listsThisMachinesOwnListener() async throws {
        let (socket, port) = try NetworkProbeTests.listen()
        defer { close(socket) }
        let listeners = try await PortUsage.list().get()
        #expect(listeners.contains { $0.port == port && $0.pid == getpid() })
    }
}
