import BellCore
import BellUI
import Observation
import SwiftUI

/// The last DNS comparison. Shared, so leaving the page and coming back keeps it.
@MainActor @Observable
final class DNSCompareModel {
    static let shared = DNSCompareModel()

    private(set) var findings: DNSComparison.Findings?
    private(set) var verdict: DNSComparison.Verdict?
    /// The default interface's network service, for networksetup; nil when there is
    /// none to name, as when the traffic leaves by a VPN's tunnel.
    private(set) var service: String?
    private(set) var isRunning = false

    func run(_ host: String) {
        guard !isRunning else { return }
        isRunning = true
        findings = nil
        verdict = nil
        Task {
            async let network = LocalNetwork.read()
            let found = await DNSComparison.run(host)
            service = await network.defaultInterface.flatMap(LocalNetwork.serviceName(on:))
            findings = found
            verdict = DNSComparison.verdict(found)
            isRunning = false
        }
    }
}

/// One name asked of the system, of the servers this Mac is set to and of four public
/// ones, side by side: a server that cannot resolve what the others can is the one to
/// replace, and the lines that replace it are here to copy.
struct DNSCompareCard: View {
    @AppStorage("network.dnsHost") private var input = ""
    @State private var showCommands = false
    private let model = DNSCompareModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NetworkCardHeader(title: "DNS 对比", symbol: "list.bullet.rectangle") { EmptyView() }
            HStack(spacing: 8) {
                TextField("域名", text: $input, prompt: Text("域名或网址，如 git.example.com"))
                    .labelsHidden()
                    .font(.toolCode)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(start)
                Button(model.isRunning ? "对比中…" : "对比", action: start)
                    .buttonStyle(.bordered)
                    .disabled(model.isRunning || host == nil)
                    .help(isIPAddress ? "IP 地址不用解析，填域名" : "")
            }
            if isIPAddress {
                Text("这是 IP 地址，不用经过 DNS。填域名才能对比；要查这个 IP 能不能连上，用「连通性检查」")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.isRunning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在分别问系统、本机设置的 DNS 和四家公共 DNS…")
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                }
            } else if let verdict = model.verdict, let findings = model.findings {
                verdictView(verdict)
                CardDivider()
                rows(findings)
                if verdict.suggestsSwitch { switchBox }
                if verdict.flushesCache {
                    commandBox("在终端里运行，清掉系统的 DNS 缓存（要输入开机密码）：") {
                        commandLine(DNSComparison.flushCommand, label: "清缓存的命令")
                    }
                }
                commands(findings)
            } else if !isIPAddress {
                Text("同一个域名分别问系统、本机设置的 DNS 和阿里、腾讯、Cloudflare、Google 的公共 DNS，看谁解析不出来、谁给的地址不一样")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toolCard()
    }

    /// A pasted URL or host:port is cut down to its host.
    private var host: String? {
        NetworkTarget(input).flatMap { $0.isIPAddress ? nil : $0.host }
    }

    private var isIPAddress: Bool { NetworkTarget(input)?.isIPAddress == true }

    private func start() {
        if let host { model.run(host) }
    }

    private func verdictView(_ verdict: DNSComparison.Verdict) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            LampView(kind: verdict.tone.lamp)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            VStack(alignment: .leading, spacing: 4) {
                Text(verdict.headline).font(.rowTitle)
                ForEach(verdict.notes, id: \.self) { note in
                    Text(note).font(.rowDetail).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    private func rows(_ findings: DNSComparison.Findings) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
            row("系统解析", detail: "浏览器和大多数程序用的", text: Self.text(findings.system),
                failed: findings.system.isFailure)
            ForEach(findings.configured) { result in
                row(result.server.address, detail: result.server.name, text: Self.text(result.answer),
                    failed: result.answer.addresses.isEmpty)
            }
            ForEach(findings.publicResults) { result in
                row(result.server.address, detail: result.server.name, text: Self.text(result.answer),
                    failed: result.answer.addresses.isEmpty)
            }
        }
    }

    private func row(_ title: String, detail: String, text: String, failed: Bool) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            VStack(alignment: .trailing, spacing: 1) {
                Text(verbatim: title).font(.rowDetail.monospacedDigit())
                Text(detail).font(.rowMeta).foregroundStyle(.secondary)
            }
            .gridColumnAlignment(.trailing)
            Text(verbatim: text)
                .font(failed ? .rowDetail : .toolCode)
                .foregroundStyle(failed ? Color.bellRed : .primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    /// The lines that switch to public DNS and back, to copy: the app never changes
    /// the system's network settings itself.
    @ViewBuilder private var switchBox: some View {
        if let service = model.service {
            let lines = DNSComparison.switchCommands(service: service)
            commandBox("在终端里运行，把「\(service)」的 DNS 换成阿里和腾讯的公共 DNS（要输入开机密码）：") {
                commandLine("sudo " + lines.set, label: "换 DNS 的命令")
                Text("恢复成原来的设置（由路由器或公司网络分配）：").font(.rowMeta).foregroundStyle(.secondary)
                commandLine("sudo " + lines.undo, label: "恢复 DNS 的命令")
                Text("在公司网络里换掉 DNS 后，内网域名可能解析不了，用完记得恢复")
                    .font(.rowMeta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text("没找到正在用的网络服务（流量可能走了 VPN 或代理的隧道），给不出命令。要换 DNS，到「系统设置 › 网络」里选正在用的网络，在「详细信息 › DNS」里加 223.5.5.5")
                .font(.rowMeta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func commandBox<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.rowMeta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            content()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
    }

    private func commandLine(_ command: String, label: String) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: "$ " + command)
                .font(.toolCode)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            ToolCopyButton(value: command, label: label)
        }
    }

    @ViewBuilder private func commands(_ findings: DNSComparison.Findings) -> some View {
        Button {
            showCommands.toggle()
        } label: {
            HStack(spacing: 4) {
                Text(showCommands ? "收起命令" : "每一家的 dig 命令")
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(showCommands ? 90 : 0))
                    .imageScale(.small)
            }
        }
        .buttonStyle(.borderless)
        .font(.rowDetail)
        .foregroundStyle(.secondary)
        if showCommands {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(findings.configured + findings.publicResults) { result in
                    commandLine(result.command, label: "命令")
                }
            }
        }
    }

    static func text(_ resolution: NetworkProbes.Resolution) -> String {
        switch resolution {
        case .addresses(let found): found.prefix(4).joined(separator: "  ")
        case .failed(let reason): "解析失败：\(reason)"
        case .timedOut: "5 秒没有结果"
        }
    }

    static func text(_ answer: DNSLookup.Answer) -> String {
        switch answer {
        case .addresses(let found): found.prefix(4).joined(separator: "  ")
        case .noSuchName: "说这个域名不存在"
        case .noAddress: "有这个域名，但没有 IPv4 地址"
        case .timedOut: "没有回应"
        case .failed(let reason): "出错：\(reason)"
        }
    }
}

private extension NetworkProbes.Resolution {
    var isFailure: Bool {
        if case .addresses = self { return false }
        return true
    }
}

extension DNSComparison.Tone {
    var lamp: LampKind {
        switch self {
        case .fine: .completed
        case .notice: .waiting
        case .problem: .failed
        }
    }
}
