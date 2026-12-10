import BellCore
import BellUI
import Observation
import SwiftUI

/// This Mac's network, read when the page first opens and on 刷新, and the exit IPs
/// last looked up. Shared, so the page keeps both across visits.
@MainActor @Observable
final class LocalNetworkModel {
    static let shared = LocalNetworkModel()

    private(set) var snapshot: LocalNetwork.Snapshot?
    private(set) var isReading = false
    private(set) var exits: [PublicAddress.Path: PublicAddress.Result] = [:]
    private(set) var isLookingUp = false

    func readIfNeeded() {
        if snapshot == nil { read() }
    }

    func read() {
        guard !isReading else { return }
        isReading = true
        Task {
            snapshot = await LocalNetwork.read()
            isReading = false
        }
    }

    /// The three paths at once; each row fills in as its answer comes.
    func lookUpExits() {
        guard !isLookingUp else { return }
        isLookingUp = true
        exits = [:]
        read()
        Task {
            await withTaskGroup(of: (PublicAddress.Path, PublicAddress.Result).self) { group in
                for path in PublicAddress.Path.allCases {
                    group.addTask { (path, await PublicAddress.lookUp(path)) }
                }
                for await (path, result) in group { exits[path] = result }
            }
            isLookingUp = false
        }
    }

    var exitVerdict: String? {
        guard !isLookingUp else { return nil }
        return PublicAddress.verdict(exits, tunnel: snapshot?.routesThroughTunnel ?? false)
    }
}

/// The addresses people ask for first: this Mac's own on the LAN, its MAC, the gateway
/// and DNS, and on request the addresses websites see, which a proxy that splits
/// traffic makes differ by site.
struct LocalNetworkCard: View {
    private let model = LocalNetworkModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NetworkCardHeader(title: "本机网络", symbol: "desktopcomputer") {
                Button(model.isReading ? "读取中…" : "刷新", action: model.read)
                    .buttonStyle(.bordered)
                    .disabled(model.isReading)
                    .fixedSize()
            }
            if let snapshot = model.snapshot {
                local(snapshot)
            } else {
                Text("正在读取网卡…").font(.rowDetail).foregroundStyle(.secondary)
            }
            CardDivider()
            exits
        }
        .toolCard()
        .onAppear(perform: model.readIfNeeded)
    }

    @ViewBuilder private func local(_ snapshot: LocalNetwork.Snapshot) -> some View {
        if let primary = snapshot.primary {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                InfoRow(title: "上网网卡", value: Self.interfaceName(primary))
                if !primary.ipv4.isEmpty {
                    InfoRow(title: "内网 IP", value: primary.ipv4.joined(separator: "、"), copyable: true)
                }
                if let mac = primary.mac {
                    InfoRow(title: "MAC 地址", value: mac, copyable: true, note: Self.macNote(primary, mac: mac))
                } else if let hardware = primary.hardwareMAC {
                    InfoRow(title: "硬件 MAC", value: hardware, copyable: true,
                            note: primary.macHidden ? "macOS 不让应用读取正在用的 MAC。Wi-Fi 默认用私有地址，路由器看到的是那个，"
                                + "在「系统设置 › Wi-Fi › 详细信息」里能看到" : nil)
                }
                InfoRow(title: "网关", value: snapshot.gateway ?? "没有（流量可能全走了 VPN）", copyable: snapshot.gateway != nil)
                InfoRow(title: "DNS", value: snapshot.nameServers.isEmpty ? "-" : snapshot.nameServers.joined(separator: "、"),
                        copyable: !snapshot.nameServers.isEmpty)
                InfoRow(title: "IPv6", value: primary.ipv6.first ?? (snapshot.hasIPv6 ? "这张网卡没有，别的网卡有" : "没有公网 IPv6 地址"),
                        copyable: !primary.ipv6.isEmpty)
                ForEach(snapshot.interfaces.filter { $0.name != primary.name }) { other in
                    InfoRow(title: other.isTunnel ? "隧道网卡" : "其他网卡",
                            value: Self.interfaceName(other) + "  " + (other.ipv4 + other.ipv6).prefix(2).joined(separator: "、"))
                }
            }
        } else {
            HStack(spacing: 8) {
                LampView(kind: .failed)
                Text("没有可用的网络连接，检查 Wi-Fi 或网线").font(.rowDetail)
            }
        }
    }

    private var exits: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("出口 IP").font(.rowTitle)
                    Text("网站看到的你。开了分流代理时，国内和国外网站看到的不一样。点查询才会请求 myip.ipip.net 和 ipinfo.io")
                        .font(.rowMeta)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(model.isLookingUp ? "查询中…" : "查询", action: model.lookUpExits)
                    .buttonStyle(.bordered)
                    .disabled(model.isLookingUp)
                    .fixedSize()
            }
            if !model.exits.isEmpty || model.isLookingUp {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                    ForEach(PublicAddress.Path.allCases) { path in
                        exitRow(path)
                    }
                }
            }
            if let verdict = model.exitVerdict {
                Text(verdict).font(.rowDetail).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func exitRow(_ path: PublicAddress.Path) -> some View {
        switch model.exits[path] {
        case .found(let lookup)?:
            InfoRow(title: path.title, value: lookup.ip, copyable: true, note: lookup.place.isEmpty ? nil : lookup.place)
                .help(path.note)
        case .failed(let reason)?:
            GridRow {
                Text(path.title).font(.rowDetail).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                Text("查不到：\(reason)").font(.rowDetail).foregroundStyle(Color.bellRed)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .help(path.note)
        case nil:
            GridRow {
                Text(path.title).font(.rowDetail).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                Text("查询中…").font(.rowDetail).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    static func interfaceName(_ interface: LocalNetwork.Interface) -> String {
        if interface.isTunnel { return "\(interface.name)（VPN 或代理的 TUN 模式）" }
        return interface.displayName.map { "\($0)（\(interface.name)）" } ?? interface.name
    }

    /// macOS gives each Wi-Fi network its own made-up MAC unless told not to; the one
    /// on the hardware is then worth showing beside it.
    static func macNote(_ interface: LocalNetwork.Interface, mac: String) -> String? {
        guard LocalNetwork.isPrivateMAC(mac) else { return nil }
        let hardware = interface.hardwareMAC.flatMap { $0 == mac ? nil : "，硬件地址 \($0)" } ?? ""
        return "私有地址：macOS 给每个 Wi-Fi 随机生成的\(hardware)"
    }
}

/// One row of the network cards' facts: its name, the value, and a copy button when the
/// value is worth pasting somewhere; a quieter line below when there is more to say.
struct InfoRow: View {
    let title: String
    let value: String
    var copyable = false
    var note: String?

    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(title)
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: value)
                    .font(copyable ? .toolCode : .rowDetail)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let note {
                    Text(note).font(.rowMeta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if copyable {
                ToolCopyButton(value: value, label: title)
            } else {
                Color.clear.frame(width: 16, height: 1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
