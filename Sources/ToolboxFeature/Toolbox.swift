import BellUI
import SwiftUI

/// 工具箱: small standalone utilities, one card each.
public enum ToolboxPage {
    public static let feature = FeaturePage(
        id: "toolbox", title: "工具箱", symbol: "briefcase", note: "会话日志、ID 转换、时间戳、JWT 解码等小工具",
        layout: .grid,
        cards: [
            FeatureCard(id: "workerLog", title: "会话日志", note: "按房间名查找 OSS 日志") { context in
                WorkerLogEntry(importConfig: context.openTransferSettings)
            },
            FeatureCard(id: "idConverter", title: "ID 转换", note: "UUID 和短 ID 互转") { _ in IDConverterCard() },
            FeatureCard(id: "timestamp", title: "时间戳", note: "Unix 时间戳和日期互转") { _ in TimestampCard() },
            FeatureCard(id: "jwt", title: "JWT 解码", note: "看 JWT 的头和载荷，不验签") { _ in JWTCard() },
        ]
    )
}

/// The log search once environments are imported, and how to import them until then.
private struct WorkerLogEntry: View {
    let importConfig: @MainActor () -> Void
    private let config = ToolboxConfigStore.shared

    var body: some View {
        if config.environments.isEmpty {
            WorkerLogSetupCard(importConfig: importConfig)
        } else {
            WorkerLogCard(environments: config.environments)
        }
    }
}

private struct WorkerLogSetupCard: View {
    let importConfig: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkspaceSectionTitle(title: "会话日志", symbol: "doc.text.magnifyingglass")
            Text("导入日志环境配置后，即可按房间名查找 OSS 日志。")
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("导入日志配置…", systemImage: "square.and.arrow.down", action: importConfig)
                .buttonStyle(.bordered)
        }
        .toolCard()
    }
}
