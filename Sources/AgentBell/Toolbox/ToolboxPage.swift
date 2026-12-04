import SwiftUI

/// A small collection of standalone utilities.
struct ToolboxPage: View {
    let importConfig: () -> Void
    private let config = ToolboxConfigStore.shared

    var body: some View {
        WorkspacePage(maxWidth: BellLayout.toolboxWidth) { width in
            ScrollView {
                let layout = width >= 860
                    ? AnyLayout(HStackLayout(alignment: .top, spacing: BellLayout.sectionGap))
                    : AnyLayout(VStackLayout(alignment: .leading, spacing: BellLayout.sectionGap))
                layout {
                    if config.environments.isEmpty {
                        WorkerLogSetupCard(importConfig: importConfig)
                    } else {
                        WorkerLogCard(environments: config.environments)
                    }
                    IDConverterCard()
                }
                .frame(width: width, alignment: .leading)
                .padding(.vertical, BellLayout.inset)
            }
        }
    }
}

private struct WorkerLogSetupCard: View {
    let importConfig: () -> Void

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
