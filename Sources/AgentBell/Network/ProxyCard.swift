import BellCore
import BellUI
import SwiftUI

/// Which way each tool reaches the internet, and a GitHub download straight and through
/// the proxy side by side. A tool that goes direct while a proxy is in use elsewhere is
/// the usual reason a `git pull` crawls; its row offers the lines that fix it, to copy,
/// never written for the user.
struct ProxyCard: View {
    @State private var expanded: Set<String> = []
    private let model = ProxyCheckModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NetworkCardHeader(title: "代理", symbol: "arrow.left.arrow.right") {
                Button(model.isReading ? "检查中…" : "重新检查", action: model.read)
                    .buttonStyle(.bordered)
                    .disabled(model.isReading)
                    .fixedSize()
            }
            if model.rows.isEmpty {
                Text("正在读取代理设置…").font(.rowDetail).foregroundStyle(.secondary)
            } else {
                summary
                CardDivider()
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(model.rows) { row in rowView(row) }
                }
            }
            CardDivider()
            speed
        }
        .toolCard()
        .onAppear(perform: model.readIfNeeded)
    }

    /// Which tools need a look, so the one row that matters is named before the list.
    private var summary: some View {
        let worst: ProxyAudit.Row.Route = model.rows.contains { $0.route == .broken } ? .broken
            : model.rows.contains { $0.route == .bypasses } ? .bypasses : .proxied
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            LampView(kind: worst == .proxied ? .completed : worst.lamp)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            VStack(alignment: .leading, spacing: 4) {
                Text(ProxyAudit.summary(model.rows)).font(.rowTitle)
                Text("每个工具各读各的设置：浏览器看系统代理，终端看环境变量，git 走 SSH 时只看 ~/.ssh/config")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func rowView(_ row: ProxyAudit.Row) -> some View {
        let open = expanded.contains(row.tool)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LampView(kind: row.route.lamp)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                Text(row.tool)
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .frame(width: 76, alignment: .leading)
                Text(row.summary)
                    .font(.rowDetail)
                    .foregroundStyle(row.route == .broken ? Color.bellRed : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if row.fix != nil {
                    Button(open ? "收起" : "怎么改") {
                        if open { expanded.remove(row.tool) } else { expanded.insert(row.tool) }
                    }
                    .buttonStyle(.borderless)
                    .font(.rowDetail)
                    .foregroundStyle(.tint)
                    .fixedSize()
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(row.tool)，\(row.route.label)，\(row.summary)")
            if open, let fix = row.fix { fixBox(fix, note: row.fixNote) }
        }
    }

    private func fixBox(_ fix: String, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Text(verbatim: fix)
                    .font(.toolCode)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ToolCopyButton(value: fix, label: "配置")
            }
            if let note {
                Text(note).font(.rowMeta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
        .padding(.leading, 20)
    }

    private var speed: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("GitHub 下载速度").font(.rowTitle)
                    Text("用 HTTPS 从 github.com 下载一个源码包，直连和走代理各测一次，每次最多 8 秒")
                        .font(.rowMeta)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(model.isMeasuring ? "测速中…" : "测速", action: model.compareSpeed)
                    .buttonStyle(.bordered)
                    .disabled(model.isMeasuring || model.readings == nil)
                    .fixedSize()
            }
            if model.direct != nil || model.isMeasuring {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                    speedRow("直连", model.direct, waiting: model.isMeasuring)
                    if let proxy = model.comparedProxy {
                        speedRow("走代理 \(proxy.label)", model.proxied, waiting: model.isMeasuring)
                    }
                }
            }
            if let verdict = model.verdict {
                Text(verdict).font(.rowDetail).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func speedRow(_ title: String, _ result: DownloadSpeed.Result?, waiting: Bool) -> some View {
        GridRow {
            Text(title).font(.rowDetail).foregroundStyle(.secondary)
            switch result {
            case .measured(let rate, let firstByte):
                Text("\(DownloadSpeed.label(rate))，首字节 \(firstByte) 毫秒")
                    .font(.rowDetail.monospacedDigit())
            case .failed(let reason):
                Text("失败：\(reason)").font(.rowDetail).foregroundStyle(Color.bellRed)
            case nil:
                Text(waiting ? "测速中…" : "-").font(.rowDetail).foregroundStyle(.secondary)
            }
        }
    }
}

extension ProxyAudit.Row.Route {
    /// Only a row that needs a look is coloured; the summary above carries the all-clear.
    var lamp: LampKind {
        switch self {
        case .proxied, .direct: .faint
        case .bypasses: .waiting
        case .broken: .failed
        }
    }

    var label: String {
        switch self {
        case .proxied: "走代理"
        case .direct: "直连"
        case .bypasses: "没走代理"
        case .broken: "代理连不上"
        }
    }
}
