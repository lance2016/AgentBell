import AppKit
import BellUI
import SwiftUI

/// What this version adds, opened from Settings › About. Update `items` with each release,
/// and add the same version to CHANGELOG.md; scripts/release.sh stops a new minor version
/// whose items are unchanged.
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
        Item(symbol: "list.bullet.clipboard",
             title: "需求按类型走",
             detail: "新需求先出技术方案再建任务，Bug 先排查再决定改不改，补充并进原需求或交给它的任务。详情页顶部写着下一步做什么。"),
        Item(symbol: "doc.text.magnifyingglass",
             title: "方案页",
             detail: "在需求上选一个项目开 Claude 会话，它读需求和代码，把方案写进 plan.md，不改代码。看完点「通过」，按方案的拆分建任务。"),
        Item(symbol: "arrowshape.turn.up.left",
             title: "飞书里回复卡片就是补充",
             detail: "回复一张已提交的需求卡片，会记成这条需求的补充。需求列表可以搜索，按提出人、来源、类型分组。"),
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
