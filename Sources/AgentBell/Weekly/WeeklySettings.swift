import AppKit
import BellCore
import SwiftUI

/// Settings › 工作流 › 周报: the prompt and model, and where reports are kept.
struct WeeklySettings: View {
    @AppStorage(WeeklyPreference.template) private var template = WeeklyRunner.defaultTemplate
    @AppStorage(WeeklyPreference.monthlyTemplate) private var monthlyTemplate = WeeklyRunner.monthlyTemplate
    @AppStorage(WeeklyPreference.model) private var model = ClaudeModel.recommended

    var body: some View {
        Section("周报和月报") {
            LabeledContent("模型") {
                Picker("模型", selection: $model) {
                    ForEach(ClaudeModel.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            .id(WorkflowSettingsDestination.weekly)
            TemplateRow(
                title: "周报模板", text: $template, defaultText: WeeklyRunner.defaultTemplate,
                variables: "可用变量：{{period}}（本周或上周）、{{next_period}}（它的下一周：下周或本周）、{{days}}（如 11月23日 – 11月29日）。勾选的素材（会话、开发任务、审查）会附在模板后面。"
            )
            TemplateRow(
                title: "月报模板", text: $monthlyTemplate, defaultText: WeeklyRunner.monthlyTemplate,
                variables: "可用变量：{{period}}（本月或上月）、{{next_period}}（下月或本月）、{{days}}（如 11月1日 – 11月30日）。当月的周报、开发任务和审查记录会附在模板后面，没有周报的那几周用会话记录补。"
            )
            LabeledContent {
                // Fixed folder, so one action: a button, not a menu of one item.
                Button("在访达中显示") {
                    let root = WeeklyArchive.defaultRoot
                    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(root)
                }
            } label: {
                Text("保存位置")
                FolderPath(folder: WeeklyArchive.defaultRoot, note: "每份周报保存为一个文件夹，内含 report.md。")
            }
        }
    }
}
