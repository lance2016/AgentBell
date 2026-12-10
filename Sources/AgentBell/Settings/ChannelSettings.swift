import BellCore
import BellUI
import SwiftUI

/// 飞书机器人, in the order it is set up: the connection, requests waiting for an answer,
/// the members, what is pushed, and small talk. Members only ever come in through 申请开通
/// in Feishu, so nothing here asks for an open_id or looks a name up.
struct ChannelSettings: View {
    let feishu: FeishuChannel

    @AppStorage(FeishuChannel.Key.enabled) private var enabled = false
    @AppStorage(FeishuChannel.Key.appID) private var appID = ""
    @AppStorage(FeishuChannel.Key.push) private var push = FeishuChannel.PushMode.away
    @AppStorage(FeishuChannel.Key.showContent) private var showContent = false
    @AppStorage(FeishuChat.Key.enabled) private var chatEnabled = false
    @State private var editingCredentials = false
    @State private var editingChat = false
    @State private var editingPrompts = false
    @State private var showingHistory = false
    @State private var member: MemberEditor.Mode?
    @State private var showAllRequests = false
    @State private var showAllPeople = false

    /// Rows shown while a list is folded; UI_DESIGN.md §6.
    private static let foldedRequests = 3
    private static let foldedPeople = 5

    var body: some View {
        Form {
            Section { SettingsPaneHeader(.channels) }
            Section("连接") {
                connectionRow
                LabeledContent {
                    Button(appID.isEmpty ? "填写…" : "更改…") { editingCredentials = true }
                } label: {
                    Text("应用凭证")
                    Text(credentialsNote)
                }
            }
            if !feishu.access.pending.isEmpty { requestsSection }
            membersSection
            pushSection
            chatSection
        }
        .sheet(isPresented: $editingCredentials) { FeishuCredentialsEditor(feishu: feishu, appID: appID) }
        .sheet(item: $member) { MemberEditor(feishu: feishu, mode: $0) }
        .sheet(isPresented: $showingHistory) { AccessHistorySheet(access: feishu.access) }
        .sheet(isPresented: $editingChat) { ChatEndpointEditor(chat: feishu.chat) }
        .sheet(isPresented: $editingPrompts) { ChatContextEditor(chat: feishu.chat) }
    }

    // MARK: Connection

    /// The lamp and what it means, with the switch that connects now and at every launch.
    private var connectionRow: some View {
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
            if enabled, feishu.isConfigured, needsRetry {
                Button("重试") { feishu.connect() }
            }
            Toggle("启用飞书机器人", isOn: Binding(get: { enabled }, set: { feishu.setEnabled($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(!enabled && !feishu.isConfigured)
        }
    }

    /// Switched on but not connecting: failed for good, or the secret could not be read.
    private var needsRetry: Bool {
        switch feishu.status {
        case .failed, .disconnected: true
        default: false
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
            return (enabled ? "没有连上，点「重试」" : "打开后连接，以后随\(AppBrand.displayName)启动自动连接", false)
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

    private var credentialsNote: String {
        if appID.isEmpty { return "飞书开放平台里应用的 App ID 和 App Secret" }
        return feishu.hasSecret ? "\(appID) · Secret 已存入钥匙串" : "\(appID) · 还没填写 App Secret"
    }

    // MARK: People

    private var requestsSection: some View {
        let requests = feishu.access.pending
        return Section {
            ForEach(requests.prefix(showAllRequests ? requests.count : Self.foldedRequests)) { request in
                AccessRequestRow(request: request) {
                    feishu.access.decide(request.id, granted: nil, by: AppBrand.displayName)
                } approve: {
                    member = .approve(request)
                }
            }
            if requests.count > Self.foldedRequests {
                FoldRow(hidden: requests.count - Self.foldedRequests, unit: "个申请", expanded: $showAllRequests)
            }
        } header: {
            Text("待审批")
        } footer: {
            if !feishu.people.contains(where: \.isAdmin) {
                Text("还没有管理员，申请只在这里出现。同意时打开「管理员」，以后的申请也会发到他的飞书")
            }
        }
    }

    private var membersSection: some View {
        let people = feishu.people
        return Section {
            if people.isEmpty {
                Text("还没有成员。同事私聊机器人会收到申请表，提交后在上面同意")
                    .foregroundStyle(.secondary)
            }
            ForEach(people.prefix(showAllPeople ? people.count : Self.foldedPeople)) { person in
                PersonRow(person: person) { member = .edit(person.id) }
            }
            if people.count > Self.foldedPeople {
                FoldRow(hidden: people.count - Self.foldedPeople, unit: "人", expanded: $showAllPeople)
            }
            LabeledContent {
                Button("查看…") { showingHistory = true }
                    .disabled(feishu.access.history.isEmpty)
            } label: {
                Text("申请记录")
                Text(feishu.access.history.isEmpty ? "还没有处理过的申请" : "处理过 \(feishu.access.history.count) 个申请")
            }
        } header: {
            Text("成员")
        } footer: {
            Text("每人只能用勾选的功能，群里还要 @ 机器人")
        }
        // Someone just let in lands past the fold: unfold so they can be seen.
        .onChange(of: feishu.people.count) { old, new in
            if new > old, new > Self.foldedPeople { showAllPeople = true }
        }
    }

    // MARK: Push

    private var pushSection: some View {
        Section("推送") {
            LabeledContent {
                Picker("会话提醒", selection: $push) {
                    ForEach(FeishuChannel.PushMode.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            } label: {
                Text("会话提醒")
                Text("等你确认、出错、长回合做完时发卡片。离开电脑指 5 分钟没动或已锁屏")
            }
            if push != .off { targetRow }
            Toggle(isOn: $showContent) {
                Text("卡片里显示具体内容")
                Text("关着时只写项目、分支和状态")
            }
        }
    }

    private var targetRow: some View {
        let target = feishu.target
        return LabeledContent {
            HStack(spacing: 8) {
                if let target {
                    // Admins only, each in a direct chat: sessions are private.
                    Picker("发到", selection: Binding(get: { target }, set: { feishu.setTarget($0) })) {
                        ForEach(feishu.destinations, id: \.self) { Text(feishu.title(of: $0)).tag($0) }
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
            } else {
                Text(target == nil ? "先把一位成员设为管理员" : "只私聊发给管理员，窗口里发起的审查结果也发这里")
            }
        }
    }

    // MARK: Small talk

    private var chatSection: some View {
        Section("闲聊") {
            Toggle(isOn: $chatEnabled) {
                Text("用模型回复闲聊")
                Text(chatEnabled && !feishu.chat.isConfigured ? "先填写模型接口，填好之前照旧回指令列表" : "不是指令的话交给模型回答，原文会发到这个接口")
            }
            LabeledContent {
                Button(feishu.chat.endpoint == nil ? "填写…" : "更改…") { editingChat = true }
            } label: {
                Text("模型接口")
                Text(chatEndpointNote)
            }
            LabeledContent {
                Button("管理…") { editingPrompts = true }
            } label: {
                Text("提示词和工具")
                Text(promptsNote)
            }
        }
    }

    private var promptsNote: String {
        let chat = feishu.chat
        let prompts = chat.prompts.custom.isEmpty ? "默认提示词" : "改过 \(chat.prompts.custom.count) 段"
        let memory = chat.rounds == 0 ? "不记上下文" : "记住 \(chat.rounds) 轮"
        return "\(prompts) · \(RemoteChatTool.allCases.count) 个工具 · \(memory)"
    }

    private var chatEndpointNote: String {
        let chat = feishu.chat
        guard let endpoint = chat.endpoint else { return "OpenAI 兼容的接口：地址、模型和 API Key" }
        let host = endpoint.baseURL.host ?? endpoint.baseURL.absoluteString
        return "\(endpoint.model) · \(host) · " + (chat.hasKey ? "Key 已存入钥匙串" : "还没填写 API Key")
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
        SettingsSheet(title: "飞书应用凭证") {
            Section {
                TextField("App ID", text: $appID, prompt: Text("cli_ 开头"))
                SecureField("App Secret", text: $secret,
                            prompt: Text(feishu.hasSecret ? "已保存，留空不修改" : "必填"))
            } footer: {
                SheetNote("在飞书开放平台的应用页「凭证与基础信息」里。App Secret 只存在本机钥匙串")
            }
            if let error {
                Section { InlineError(error) }
            }
        } buttons: {
            Spacer()
            Button("取消", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("保存") { save() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
        }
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

/// A settings sheet: a title, a grouped form sized to its content, and a row of buttons.
struct SettingsSheet<Content: View, Buttons: View>: View {
    let title: String
    var scrolls = false
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.headline).padding(.top, 16)
            if scrolls {
                Form { content }.formStyle(.grouped)
            } else {
                Form { content }
                    .formStyle(.grouped)
                    .scrollDisabled(true)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack { buttons }.padding(16)
        }
        .frame(width: SettingsWindowController.minContentWidth)
    }
}

/// The small text under a group in a sheet.
struct SheetNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
