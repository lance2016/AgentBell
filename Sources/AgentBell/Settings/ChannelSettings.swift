import BellCore
import SwiftUI

/// 飞书机器人: Feishu's switch, connection, credentials, allowlist, a test message, small
/// talk and the recent traffic. UI_DESIGN.md §6: the connection row reads as the Claude Code row does.
struct ChannelSettings: View {
    let feishu: FeishuChannel

    @AppStorage(FeishuChannel.Key.enabled) private var enabled = false
    @AppStorage(FeishuChannel.Key.appID) private var appID = ""
    @AppStorage(FeishuChannel.Key.push) private var push = FeishuChannel.PushMode.away
    @AppStorage(FeishuChannel.Key.showContent) private var showContent = false
    @AppStorage(FeishuChat.Key.enabled) private var chatEnabled = false
    @State private var editingCredentials = false
    @State private var editingChat = false
    /// The open_id the add sheet starts with: empty for 添加…, the sender's for 加入名单.
    @State private var adding: PersonDraft?

    /// Rows of 最近通信 shown; the channel keeps a few more.
    private static let shownActivity = 10

    var body: some View {
        Form {
            Section { SettingsPaneHeader(.channels) }
            Section("连接") {
                Toggle(isOn: Binding(get: { enabled }, set: { feishu.setEnabled($0) })) {
                    Text("启用飞书机器人")
                    Text("开着时随\(AppBrand.displayName)启动自动连接，不需要公网地址")
                }
                statusRow
                LabeledContent {
                    Button(appID.isEmpty ? "填写…" : "更改…") { editingCredentials = true }
                } label: {
                    Text("应用凭证")
                    Text(credentialsNote)
                }
            }
            Section("可以控制的人") {
                if feishu.people.isEmpty {
                    Text("还没有人。名单为空时，谁发来的消息都不处理")
                        .foregroundStyle(.secondary)
                }
                ForEach(feishu.people) { person in
                    PersonRow(person: person) { feishu.remove(person.id) }
                }
                HStack {
                    Text("群里还要 @ 机器人才处理")
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("添加…") { adding = PersonDraft(openID: "") }
                }
            }
            Section("推送") {
                testRow
                LabeledContent {
                    Picker("会话提醒", selection: $push) {
                        ForEach(FeishuChannel.PushMode.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    Text("会话提醒")
                    Text("等你确认、出错、长回合做完时发卡片，种类和「通知」页一致；窗口里发起的审查做完也发。离开电脑指 5 分钟没动键盘鼠标，或已锁屏")
                }
                Toggle(isOn: $showContent) {
                    Text("卡片里显示具体内容")
                    Text("会话标题、提问、回复和任务名会发到飞书的服务器。关着时只写项目、分支和状态")
                }
            }
            Section("闲聊") {
                Toggle(isOn: $chatEnabled) {
                    Text("用模型回复闲聊")
                    Text(chatToggleNote)
                }
                LabeledContent {
                    Button(feishu.chat.endpoint == nil ? "填写…" : "更改…") { editingChat = true }
                } label: {
                    Text("模型接口")
                    Text(chatEndpointNote)
                }
            }
            Section("最近通信") {
                if feishu.activity.isEmpty {
                    Text("还没有消息。连接后在飞书里私聊机器人，或在群里 @ 它")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(feishu.activity.prefix(Self.shownActivity)) { entry in
                        ActivityRow(entry: entry, senderName: entry.senderID.flatMap(feishu.name(of:))) {
                            adding = PersonDraft(openID: $0)
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $editingCredentials) {
            FeishuCredentialsEditor(feishu: feishu, appID: appID)
        }
        .sheet(item: $adding) { draft in
            PersonEditor(feishu: feishu, openID: draft.openID)
        }
        .sheet(isPresented: $editingChat) {
            ChatEndpointEditor(chat: feishu.chat)
        }
    }

    // MARK: Small talk

    private var chatToggleNote: String {
        if chatEnabled && !feishu.chat.isConfigured { return "先填写模型接口，填好之前照旧回指令列表" }
        return "不是指令、也没有 MR 链接的话交给模型回答，原文会发到下面的接口。关着时回指令列表"
    }

    private var chatEndpointNote: String {
        let chat = feishu.chat
        guard let endpoint = chat.endpoint else { return "OpenAI 兼容的接口，填地址、模型和 API Key" }
        let host = endpoint.baseURL.host ?? endpoint.baseURL.absoluteString
        return "\(endpoint.model) · \(host) · " + (chat.hasKey ? "API Key 已存入钥匙串" : "还没填写 API Key")
    }

    private var credentialsNote: String {
        if appID.isEmpty { return "填写飞书开放平台里应用的 App ID 和 App Secret" }
        return feishu.hasSecret ? "\(appID) · App Secret 已存入钥匙串" : "\(appID) · 还没填写 App Secret"
    }

    // MARK: Connection

    private var statusRow: some View {
        HStack(spacing: 8) {
            LampView(kind: lamp)
            VStack(alignment: .leading, spacing: 2) {
                Text(statusTitle)
                if let detail = statusDetail {
                    Text(detail.text)
                        .font(.rowDetail)
                        .foregroundStyle(detail.isError ? Color.bellRed : .secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            switch feishu.status {
            case .notConfigured:
                EmptyView()
            case .disconnected:
                Button("连接") { feishu.connect() }
            case .failed:
                Button("重新连接") { feishu.connect() }
            case .connecting, .connected:
                // No confirmation: connecting again undoes it.
                Button("断开") { feishu.disconnect() }
            }
        }
    }

    private var lamp: LampKind {
        switch feishu.status {
        case .notConfigured, .disconnected: .faint
        case .connecting: .working
        case .connected: .completed
        case .failed: .failed
        }
    }

    private var statusTitle: String {
        switch feishu.status {
        case .notConfigured: "未配置"
        case .disconnected: "未连接"
        case .connecting(let attempt, _, _): attempt == 0 ? "连接中…" : "连接中断，正在重连"
        case .connected: "已连接"
        case .failed: "连接异常"
        }
    }

    private var statusDetail: (text: String, isError: Bool)? {
        switch feishu.status {
        case .notConfigured:
            return ("先填写应用凭证", false)
        case .disconnected:
            return (enabled ? "已手动断开，下次启动会自动连接" : "启用后才会自动连接", false)
        case .connecting(let attempt, let error, _):
            guard let error else { return nil }
            return ("\(error)，第 \(attempt) 次重试", false)
        case .connected(let since, let bot):
            let time = since.formatted(date: .omitted, time: .shortened)
            return (bot.map { "机器人「\($0)」· \(time) 起" } ?? "\(time) 起", false)
        case .failed(let reason):
            return (reason, true)
        }
    }

    // MARK: Test message

    private var testRow: some View {
        let destinations = feishu.destinations
        let target = feishu.target
        return LabeledContent {
            HStack(spacing: 8) {
                if let target {
                    Picker("发到", selection: Binding(get: { target }, set: { feishu.setTarget($0) })) {
                        // People first, then groups, each in a steady order.
                        ForEach(destinations.filter { $0.chatKind == .direct }, id: \.self) { destination in
                            Text(feishu.title(of: destination)).tag(destination)
                        }
                        if destinations.contains(where: { $0.chatKind == .group }) {
                            Divider()
                        }
                        ForEach(destinations.filter { $0.chatKind == .group }, id: \.self) { destination in
                            Text(feishu.title(of: destination)).tag(destination)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                Button("测试") { Task { await feishu.sendTest() } }
                    .disabled(feishu.sendingTest || target == nil || !feishu.isConfigured)
            }
        } label: {
            Text("发到")
            if let result = feishu.testResult {
                Text(result.text).foregroundStyle(result.failed ? Color.bellRed : .secondary)
            } else if target == nil {
                Text("先在「可以控制的人」里加人")
            } else if let target, feishu.isUnnamed(target) {
                Text("群名要等飞书应用开了「获取群组信息」权限后，下次连接时补上")
            } else if target?.chatKind == .group {
                Text("群里所有人都能看到推送的卡片。在飞书里发的指令和审查，总是回复在原消息下面")
            } else {
                Text("会话提醒和窗口里发起的审查结果发到这里。在飞书里发的指令和审查，总是回复在原消息下面")
            }
        }
    }
}

/// Someone on the allowlist: the name, the open_id under it, and 移除.
private struct PersonRow: View {
    let person: FeishuChannel.Person
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if person.name.isEmpty {
                    Text("没有名字").foregroundStyle(.secondary)
                } else {
                    Text(person.name)
                }
                OpenIDText(id: person.id)
            }
            Spacer(minLength: 8)
            // No confirmation: adding them again undoes it.
            Button("移除", action: remove)
        }
    }
}

/// An open_id: monospaced, muted, shortened in the middle, whole when selected or hovered.
private struct OpenIDText: View {
    let id: String

    var body: some View {
        Text(id)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
            .help(id)
    }
}

/// One line of 最近通信: when, which way, where, what became of it. Never the text.
private struct ActivityRow: View {
    let entry: FeishuChannel.Activity
    /// The sender's name when they are on the list.
    let senderName: String?
    let allow: (String) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(entry.at.formatted(date: .omitted, time: .standard))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(summary)
                Text(entry.outcome)
                    .font(.rowDetail)
                    .foregroundStyle(entry.failed ? Color.bellRed : .secondary)
                if senderName == nil, let sender = entry.senderID {
                    OpenIDText(id: sender)
                }
            }
            Spacer(minLength: 8)
            if let stranger = entry.strangerID {
                Button("加入名单…") { allow(stranger) }
            }
        }
    }

    private var summary: String {
        let chat = switch entry.chatKind {
        case .direct: "私聊"
        case .group: "群聊"
        case nil: "会话"
        }
        let kind = Self.typeName(entry.type)
        switch entry.direction {
        case .incoming: return [senderName, "\(chat)发来\(kind)"].compactMap { $0 }.joined(separator: " · ")
        case .outgoing: return "发到\(chat) · \(kind)"
        }
    }

    static func typeName(_ type: String) -> String {
        switch type {
        case "text": "文字"
        case "post": "富文本"
        case "image": "图片"
        case "file": "文件"
        case "audio": "语音"
        case "media": "视频"
        case "sticker": "表情"
        case "interactive": "卡片"
        default: type
        }
    }
}

/// Which open_id the add sheet opens with.
private struct PersonDraft: Identifiable {
    let openID: String
    var id: String { openID }
}

/// Adds someone to 可以控制的人. The name is looked up in Feishu's contact directory as
/// soon as the open_id is there; it can be typed when the lookup has nothing.
private struct PersonEditor: View {
    let feishu: FeishuChannel

    @Environment(\.dismiss) private var dismiss
    @State private var openID: String
    @State private var name = ""
    /// The last name Feishu gave: while the field still holds it, a new lookup may replace it.
    @State private var foundName: String?
    @State private var lookup: (text: String, failed: Bool)?

    init(feishu: FeishuChannel, openID: String) {
        self.feishu = feishu
        _openID = State(initialValue: openID)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("添加可以控制的人").font(.headline).padding(.top, 16)
            Form {
                Section {
                    TextField("open_id", text: $openID, prompt: Text("ou_ 开头"))
                    TextField("名字", text: $name, prompt: Text("查不到时自己填"))
                } footer: {
                    Text(lookup?.text ?? "open_id 在「最近通信」里能看到。每个飞书应用看到的 open_id 都不一样")
                        .font(.caption)
                        .foregroundStyle(lookup?.failed == true ? Color.bellRed : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("添加") {
                    feishu.allow(openID, name: name)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedID.isEmpty)
            }
            .padding(16)
        }
        .frame(width: SettingsWindowController.minContentWidth)
        .task(id: trimmedID) { await lookUp() }
    }

    private var trimmedID: String { openID.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Waits for typing to pause, then asks Feishu. A typed name is kept.
    private func lookUp() async {
        guard trimmedID.hasPrefix("ou_"), trimmedID.count > 10 else {
            lookup = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        lookup = ("正在查飞书里的名字…", false)
        do {
            let found = try await feishu.lookUpName(trimmedID)
            guard !Task.isCancelled else { return }
            if name.isEmpty || name == foundName { name = found }
            foundName = found
            lookup = ("名字来自飞书通讯录", false)
        } catch {
            guard !Task.isCancelled else { return }
            lookup = ("没查到名字：\(FeishuChannel.describe(error))。可以自己填", true)
        }
    }
}

/// App ID and App Secret, edited together. The secret field starts empty: a saved secret
/// is never read back into the UI, and leaving it empty keeps it.
private struct FeishuCredentialsEditor: View {
    let feishu: FeishuChannel

    @Environment(\.dismiss) private var dismiss
    @State private var appID: String
    @State private var secret = ""
    @State private var error: String?

    init(feishu: FeishuChannel, appID: String) {
        self.feishu = feishu
        _appID = State(initialValue: appID)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("飞书应用凭证").font(.headline).padding(.top, 16)
            Form {
                Section {
                    TextField("App ID", text: $appID, prompt: Text("cli_ 开头"))
                    SecureField("App Secret", text: $secret,
                                prompt: Text(feishu.hasSecret ? "已保存，留空不修改" : "必填"))
                } footer: {
                    Text("在飞书开放平台的应用页「凭证与基础信息」里。App Secret 只存在本机钥匙串，不写进配置文件和日志")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error {
                    Section { InlineError(error) }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") { save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
            .padding(16)
        }
        .frame(width: SettingsWindowController.minContentWidth)
    }

    private var canSave: Bool {
        !appID.trimmingCharacters(in: .whitespaces).isEmpty
            && (feishu.hasSecret || !secret.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private func save() {
        do {
            try feishu.saveCredentials(appID: appID, secret: secret)
            secret = ""
            dismiss()
        } catch {
            self.error = "没能存入钥匙串：\(FeishuChannel.describe(error))"
        }
    }
}
