import AppKit
import SwiftUI

/// What this version adds, opened from Settings › About. Update `items` with each release,
/// and add the same version to CHANGELOG.md.
enum ReleaseNotes {
    /// Every version's notes, kept in the repository.
    static let changelogURL = URL(string: "https://github.com/lance2016/AgentBell/blob/main/CHANGELOG.md")!

    struct Item: Identifiable {
        let symbol: String
        let title: String
        let detail: String
        var id: String { title }
    }

    static let items = [
        Item(symbol: "checkmark.shield",
             title: "提交前检查",
             detail: "提交 MR 前先看要不要 rebase，再跑仓库的格式检查（按仓库设置，可不设）。两项都通过才能提交。"),
        Item(symbol: "arrow.triangle.pull",
             title: "MR 关闭后重新交付",
             detail: "MR 状态在后台同步。关闭后任务回到交付，可以换分支重新提交，也可以解除 MR 关联从头再来。"),
        Item(symbol: "doc.text.magnifyingglass",
             title: "会话日志和设置导入导出",
             detail: "会话日志多列出 api 和 scheduler 的目录。快捷链接、常用命令和工具箱配置在一个菜单里导入导出。"),
        Item(symbol: "sparkles",
             title: "叫我\(AppBrand.displayName)",
             detail: "应用和面包终端都叫麦麦了。小橘子还在，原来的设置和记录也都保留。"),
    ]
}

struct WhatsNewView: View {
    @Environment(\.dismiss) private var dismiss

    private static let donationCode = Bundle.main.url(forResource: "alipay-qr", withExtension: "png", subdirectory: "Donate")
        .flatMap { NSImage(contentsOf: $0) }

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "开发版"
    }

    var body: some View {
        VStack(spacing: 24) {
            VStack(spacing: 6) {
                BellAppIcon(size: 56)
                Text("这一版的新变化").font(.title2.weight(.semibold))
                Text("\(AppBrand.displayName) \(version)").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 16) {
                ForEach(ReleaseNotes.items) { item in
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 18))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 28)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).font(.system(size: 13, weight: .semibold))
                            Text(item.detail)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                Link("查看全部版本的更新记录", destination: ReleaseNotes.changelogURL)
                    .font(.system(size: 12))
            }
            if let code = Self.donationCode {
                donation(code)
            }
            Button("好") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .closesOnEscape(dismiss)
        }
        .padding(28)
        .frame(width: 420)
    }

    /// A quiet thank-you jar under the notes: the code, and one line on how to use it.
    private func donation(_ code: NSImage) -> some View {
        HStack(spacing: 16) {
            Image(nsImage: code)
                .resizable()
                .interpolation(.high)
                .frame(width: 96, height: 96)
                .padding(6)
                .background(.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityLabel("支付宝收款码")
            VStack(alignment: .leading, spacing: 4) {
                Text("请作者喝杯咖啡").font(.system(size: 13, weight: .semibold))
                Text("\(AppBrand.displayName) 免费开源。觉得好用的话，用支付宝扫一扫就行。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

extension View {
    /// Esc closes a sheet whose only way out is its default button: a cancel action
    /// that is not drawn, so the sheet keeps its one visible button.
    func closesOnEscape(_ dismiss: DismissAction) -> some View {
        background {
            Button("关闭") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }
}
