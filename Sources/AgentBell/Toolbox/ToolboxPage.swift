import BellCore
import SwiftUI

/// Small tools that each do one thing, one card apiece.
struct ToolboxPage: View {
    private let config = ToolboxConfigStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                IDConverterCard()
                if config.environments.isEmpty {
                    WorkerLogSetupCard()
                } else {
                    WorkerLogCard(environments: config.environments)
                }
            }
            .padding(BellLayout.inset)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
    }
}

/// Where the log finder stands until its settings are imported: they hold company
/// addresses, so they come from a teammate's file rather than with the app.
private struct WorkerLogSetupCard: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "doc.text.magnifyingglass")
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("会话日志")
                    .font(.rowTitle)
                    .accessibilityAddTraits(.isHeader)
                Text("按房间名找到会话日志在 OSS 上的目录。导入同事导出的工具箱配置后就能用。")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            ToolboxConfigMenu()
        }
        .padding(14)
        .modifier(SessionGroupSurface())
    }
}
