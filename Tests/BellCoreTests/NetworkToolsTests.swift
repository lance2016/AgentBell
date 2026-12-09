import BellCore
import Foundation
import Testing

struct DNSLookupTests {
    @Test func readsAddressesPastACNAME() {
        let output = """
        ;; Got answer:
        ;; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 4528
        ;; flags: qr rd ra; QUERY: 1, ANSWER: 3, AUTHORITY: 0, ADDITIONAL: 1

        ;; ANSWER SECTION:
        www.example.com.\t60\tIN\tCNAME\tedge.example.net.
        edge.example.net.\t60\tIN\tA\t203.0.113.7
        edge.example.net.\t60\tIN\tA\t203.0.113.8
        """
        #expect(DNSLookup.parse(output) == .addresses(["203.0.113.7", "203.0.113.8"]))
    }

    @Test func tellsTheFailuresApart() {
        #expect(DNSLookup.parse(";; ->>HEADER<<- opcode: QUERY, status: NXDOMAIN, id: 1") == .noSuchName)
        #expect(DNSLookup.parse(";; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1") == .noAddress)
        #expect(DNSLookup.parse(";; ->>HEADER<<- opcode: QUERY, status: SERVFAIL, id: 1") == .failed("SERVFAIL"))
        #expect(DNSLookup.parse(";; connection timed out; no servers could be reached") == .timedOut)
        #expect(DNSLookup.parse("") == .failed("dig 没有输出"))
    }

    @Test func readsTheHostsFile() {
        let text = """
        127.0.0.1\tlocalhost
        # 10.0.0.9 git.example.com
        10.0.0.5  git.example.com  git   # office mirror
        """
        #expect(DNSLookup.hostsEntries(for: "Git.Example.com", in: text) == ["10.0.0.5"])
        #expect(DNSLookup.hostsEntries(for: "example.com", in: text).isEmpty)
    }
}

struct DNSComparisonTests {
    private func result(_ address: String, _ answer: DNSLookup.Answer, name: String = "公共") -> DNSLookup.Result {
        DNSLookup.Result(server: .init(name: name, address: address), answer: answer, command: "", output: "")
    }

    @Test func blamesTheConfiguredServerWhenAPublicOneResolves() {
        let findings = DNSComparison.Findings(
            host: "git.example.com", system: .failed("找不到这个域名"),
            configured: [result("192.168.1.1", .noSuchName, name: "本机设置")],
            publicResults: [result("223.5.5.5", .addresses(["203.0.113.7"]), name: "阿里 DNS")])
        let verdict = DNSComparison.verdict(findings)
        #expect(verdict.tone == .problem)
        #expect(verdict.suggestsSwitch)
        #expect(verdict.headline.contains("192.168.1.1"))
        #expect(verdict.notes.first == "阿里 DNS 223.5.5.5 能解析到 203.0.113.7")
    }

    @Test func aConfiguredServerThatAnswersPointsAtTheCache() {
        let findings = DNSComparison.Findings(
            host: "git.example.com", system: .timedOut,
            configured: [result("192.168.1.1", .addresses(["10.0.0.5"]), name: "本机设置")],
            publicResults: [result("223.5.5.5", .noSuchName)])
        let verdict = DNSComparison.verdict(findings)
        #expect(verdict.headline == "系统解析失败，但本机的 DNS 服务器能解析")
        #expect(verdict.flushesCache)
        #expect(!verdict.suggestsSwitch)
    }

    @Test func aNameNoServerKnowsIsMisspelt() {
        let findings = DNSComparison.Findings(
            host: "gti.example.com", system: .failed("找不到这个域名"),
            configured: [result("192.168.1.1", .noSuchName)], publicResults: [result("223.5.5.5", .noSuchName)])
        #expect(DNSComparison.verdict(findings).headline == "所有 DNS 都说 gti.example.com 不存在")
    }

    @Test func anInternalNameOnlyTheCompanyServerKnowsIsFine() {
        let findings = DNSComparison.Findings(
            host: "git.example.com", system: .addresses(["10.0.0.5"]),
            publicResults: [result("223.5.5.5", .noSuchName), result("1.1.1.1", .noSuchName)])
        let verdict = DNSComparison.verdict(findings)
        #expect(verdict.tone == .fine)
        #expect(verdict.notes.last == "公共 DNS 查不到它，这是内网域名，正常")
    }

    @Test func namesFakeIPAndPrivateAnswers() {
        let fake = DNSComparison.Findings(host: "example.com", system: .addresses(["198.18.0.9"]),
                                          publicResults: [result("223.5.5.5", .addresses(["203.0.113.7"]))])
        #expect(DNSComparison.verdict(fake).headline == "系统 DNS 被代理软件接管了")
        let inside = DNSComparison.Findings(host: "example.com", system: .addresses(["10.0.0.5"]), hosts: ["10.0.0.5"],
                                            publicResults: [result("223.5.5.5", .addresses(["203.0.113.7"]))])
        let verdict = DNSComparison.verdict(inside)
        #expect(verdict.headline == "本机把 example.com 解析到了内网地址 10.0.0.5")
        #expect(verdict.notes.contains { $0.contains("/etc/hosts") })
    }

    @Test func sameAndDifferentAnswers() {
        let same = DNSComparison.Findings(host: "example.com", system: .addresses(["203.0.113.7"]),
                                          publicResults: [result("223.5.5.5", .addresses(["203.0.113.7"]))])
        #expect(DNSComparison.verdict(same).headline == "都能解析，DNS 没有问题")
        let apart = DNSComparison.Findings(host: "example.com", system: .addresses(["203.0.113.7"]),
                                           publicResults: [result("223.5.5.5", .addresses(["198.51.100.4"]))])
        #expect(DNSComparison.verdict(apart).headline == "都能解析，各家给的地址不同")
    }

    @Test func quotesAServiceNameWithSpaces() {
        #expect(DNSComparison.switchCommands(service: "Wi-Fi").set == "networksetup -setdnsservers Wi-Fi 223.5.5.5 119.29.29.29")
        #expect(DNSComparison.switchCommands(service: "USB LAN").undo == "networksetup -setdnsservers \"USB LAN\" empty")
    }
}

struct NetworkCheckPublicDNSTests {
    @Test func theConclusionSaysAPublicServerResolves() {
        var findings = NetworkDiagnosis.Findings(target: NetworkTarget(host: "git.example.com", port: nil))
        findings.dnsFailed = true
        findings.nameServers = ["192.168.1.1"]
        findings.publicDNS = DNSLookup.Result(server: .init(name: "阿里 DNS", address: "223.5.5.5"),
                                              answer: .addresses(["203.0.113.7"]), command: "", output: "")
        let conclusion = NetworkDiagnosis.conclusion(findings)
        #expect(conclusion.headline == "本机的 DNS（DNS 服务器 192.168.1.1）解析不出 git.example.com，公共 DNS 能解析")
        #expect(conclusion.notes.first == "阿里 DNS 223.5.5.5 解析到 203.0.113.7")
    }
}

struct PublicAddressTests {
    @Test func readsIPIP() {
        let found = PublicAddress.parseIPIP("当前 IP：203.0.113.7  来自于：中国 上海 上海  电信\n")
        #expect(found == .init(ip: "203.0.113.7", place: "中国 上海 电信"))
        #expect(PublicAddress.parseIPIP("<html>") == nil)
    }

    @Test func readsIPInfo() {
        let json = #"{"ip":"198.51.100.4","city":"Los Angeles","region":"California","country":"US","org":"AS64500 Example Cloud"}"#
        let found = PublicAddress.parseIPInfo(Data(json.utf8))
        #expect(found?.ip == "198.51.100.4")
        #expect(found?.place.hasSuffix("California Los Angeles Example Cloud") == true)
        #expect(PublicAddress.parseIPInfo(Data("{}".utf8)) == nil)
    }

    private func found(_ ip: String, _ place: String = "") -> PublicAddress.Result { .found(.init(ip: ip, place: place)) }

    @Test func comparesThePaths() {
        let home = "203.0.113.7", node = "198.51.100.4"
        #expect(PublicAddress.verdict([.direct: found(home), .domestic: found(home), .foreign: found(home)], tunnel: false)?
            .hasPrefix("三个出口一样：没有走代理") == true)
        #expect(PublicAddress.verdict([.direct: found(home), .domestic: found(home), .foreign: found(home)], tunnel: true)?
            .contains("TUN") == true)
        #expect(PublicAddress.verdict([.direct: found(home), .domestic: found(home), .foreign: found(node, "美国")],
                                      tunnel: false) == "国内网站直连，国外网站走代理（出口在美国）：分流正常")
        #expect(PublicAddress.verdict([.direct: found(home), .domestic: found(node), .foreign: found(node)], tunnel: false)?
            .hasPrefix("国内网站也走了代理") == true)
        #expect(PublicAddress.verdict([.direct: found(home), .domestic: found(home), .foreign: .failed("x")], tunnel: false)?
            .hasPrefix("国外的查询服务连不上") == true)
        #expect(PublicAddress.verdict([.direct: found(home)], tunnel: false) == nil)
        // Dual stack: one service answered over IPv6, so the addresses cannot be compared.
        #expect(PublicAddress.verdict([.direct: found("2001:db8::7"), .domestic: found("2001:db8::7"), .foreign: found(home)],
                                      tunnel: false)?.hasPrefix("有的出口是 IPv6") == true)
        #expect(PublicAddress.verdict([.direct: found(home), .domestic: found(node), .foreign: found(home)], tunnel: false)?
            .hasPrefix("国外网站直连") == true)
    }
}

struct LocalNetworkTests {
    @Test func tellsAPrivateMAC() {
        #expect(LocalNetwork.isPrivateMAC("3a:12:34:56:78:9a"))
        #expect(!LocalNetwork.isPrivateMAC("a4:83:e7:12:34:56"))
    }

    @Test func keepsOnlyGlobalIPv6() {
        #expect(LocalNetwork.isGlobalIPv6("2001:db8::1"))
        #expect(!LocalNetwork.isGlobalIPv6("fe80::1"))
        #expect(!LocalNetwork.isGlobalIPv6("fd12:3456::1"))
        #expect(!LocalNetwork.isGlobalIPv6("::1"))
    }

    @Test func namesTheServiceOnAnInterface() {
        #expect(LocalNetwork.serviceName(on: "utun999") == nil)
    }

    @Test func readsThisMac() async {
        let snapshot = await LocalNetwork.read()
        // Whatever the network, no interface is listed without an address.
        #expect(snapshot.interfaces.allSatisfy { !$0.ipv4.isEmpty || !$0.ipv6.isEmpty })
        if let primary = snapshot.defaultInterface, snapshot.interfaces.contains(where: { $0.name == primary }) {
            #expect(snapshot.interfaces.first?.name == primary)
        }
    }
}

struct SpeedTestTests {
    @Test func readsNetworkQuality() throws {
        let json = """
        {"base_rtt": 102.7, "dl_throughput": 61653752, "ul_throughput": 51910436, "responsiveness": 110.1,
         "interface_name": "lo0", "test_endpoint": "edge.example.com", "other": {"proxy_state": {"proxied": 94}}}
        """
        let result = try #require(SpeedTest.parse(Data(json.utf8)))
        #expect(SpeedTest.rate(result.downloadBitsPerSecond) == "61.7 Mbps")
        #expect(result.proxied)
        let direct = #"{"dl_throughput": 1000000, "interface_name": "en0", "other": {"proxy_state": {"proxied": 0}}}"#
        #expect(SpeedTest.parse(Data(direct.utf8))?.proxied == false)
        #expect(Int(result.loadedLatency ?? 0) == 544)
        #expect(SpeedTest.verdict(result).hasPrefix("下载够用；一忙起来延迟涨到 545 毫秒"))
        #expect(SpeedTest.parse(Data("{}".utf8)) == nil)
    }

    @Test func ratesInBroadbandUnits() {
        #expect(SpeedTest.rate(1_250_000_000) == "1.25 Gbps")
        #expect(SpeedTest.rate(850_000) == "850 Kbps")
        #expect(SpeedTest.bytesRate(80_000_000) == "9.5 MB/s")
    }
}

struct SiteCheckTests {
    @Test func gradesAnswers() {
        #expect(SiteCheck.grade(.answered(status: 404, milliseconds: 120)).grade == .reachable)
        #expect(SiteCheck.grade(.answered(status: 403, milliseconds: 120)).grade == .limited)
        #expect(SiteCheck.grade(.answered(status: 502, milliseconds: 120)).grade == .limited)
        #expect(SiteCheck.grade(.failed("连不上")).grade == .unreachable)
    }

    @Test func sumsUpTheRows() {
        let ok = SiteCheck.Result(route: .direct, outcome: .answered(status: 200, milliseconds: 50))
        let down = SiteCheck.Result(route: .direct, outcome: .failed("8 秒没有回应"))
        let hosts = SiteCheck.sites.map(\.host)
        #expect(SiteCheck.verdict([:]) == nil)
        #expect(SiteCheck.verdict(Dictionary(uniqueKeysWithValues: hosts.map { ($0, ok) })) == "都能连上")
        var abroadDown = Dictionary(uniqueKeysWithValues: hosts.map { ($0, down) })
        abroadDown[hosts[0]] = ok
        #expect(SiteCheck.verdict(abroadDown) == "国内正常，国外的都连不上：检查代理或 VPN 有没有开")
        var oneDown = Dictionary(uniqueKeysWithValues: hosts.map { ($0, ok) })
        oneDown["api.openai.com"] = down
        #expect(SiteCheck.verdict(oneDown) == "OpenAI API 有问题，其余正常")
        var domesticDown = Dictionary(uniqueKeysWithValues: hosts.map { ($0, ok) })
        domesticDown[hosts[0]] = down
        #expect(SiteCheck.verdict(domesticDown) == "百度（国内对照） 有问题，其余正常")
    }
}
