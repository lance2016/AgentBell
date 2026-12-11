import BellCore
import SwiftUI

/// 飞书里开发: the switch and what a new session starts with. The projects are 问项目's.
struct DevSessionsSection: View {
    let dev: RemoteDevSessions
    let projects: Int

    @AppStorage(RemoteDevSessions.Key.enabled) private var enabled = false
    @AppStorage(RemoteDevSessions.Key.model) private var model = ""
    @AppStorage(RemoteDevSessions.Key.mode) private var mode = DevStartMode.direct.rawValue
    @AppStorage(RemoteDevSessions.Key.limit) private var limit = RemoteDevSessions.defaultLimit

    var body: some View {
        Section {
            Toggle(isOn: $enabled) {
                Text("在飞书里发起开发")
                Text(enabled && projects == 0 ? "先在下面「问项目」里添加项目" : "管理员私聊发「开发 要做的事」，确认后在这台 Mac 上跑 Claude Code")
            }
            if enabled {
                // As every settings row: the label on the left, the menu at its own width.
                LabeledContent("默认模型") {
                    Picker("默认模型", selection: $model) {
                        ForEach(DevModel.options, id: \.value) { Text($0.title).tag($0.value) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                LabeledContent("默认开始方式") {
                    Picker("默认开始方式", selection: $mode) {
                        ForEach(DevStartMode.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                LabeledContent {
                    Picker("同时在跑", selection: $limit) {
                        ForEach(RemoteDevSessions.limitChoices, id: \.self) { Text("\($0) 个").tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    Text("同时在跑")
                    Text(status)
                }
            }
        } header: {
            Text("飞书里开发")
        } footer: {
            Text("确认卡片里可以改说明、项目、分支和模型，点「开始开发」才开工。每次从 origin 新建 worktree 和开发任务，权限和你在终端里一样；跑的时候 Mac 不会空闲睡眠")
        }
    }

    private var status: String {
        let open = dev.records.filter { !$0.ended }.count
        let running = dev.runningIDs.count
        if open == 0 { return "到了这个数，新的要等前面的做完才能开始" }
        return "现在在跑 \(running) 个，没结束的会话 \(open) 个"
    }
}
