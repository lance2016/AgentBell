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
    @State private var editingContext = false
    /// The person sheet: someone new (empty, or the sender's open_id for 加入名单), or someone
    /// on the list to change.
    @State private var editingPerson: PersonDraft?
    @State private var showAllRequests = false
    @State private var showAllPeople = false
    @State private var showAllActivity = false

    /// Rows shown while a list is folded; UI_DESIGN.md §6.
    private static let foldedRequests = 3
    private static let foldedPeople = 5
    private static let foldedActivity = 3
    /// Rows of 最近通信 shown when unfolded; the channel keeps a few more.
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
            Section {
                let requests = feishu.access.pending
                ForEach(requests.prefix(showAllRequests ? requests.count : Self.foldedRequests)) { request in
                    AccessRequestRow(request: request) { role in
                        feishu.access.decide(request.id, role: role, by: AppBrand.displayName)
                    }
                }
                if requests.count > Self.foldedRequests {
                    FoldRow(hidden: requests.count - Self.foldedRequests, unit: "个申请", expanded: $showAllRequests)
                }
                if !requests.isEmpty, !feishu.people.contains(where: \.isAdmin) {
                    Text("还没有管理员，审批卡片不会发到飞书。在成员的「编辑…」里打开「管理员」")
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                }
                if feishu.people.isEmpty {
                    Text("还没有人。名单为空时，谁发来的消息都不处理")
                        .foregroundStyle(.secondary)
                }
                let people = feishu.people
                ForEach(people.prefix(showAllPeople ? people.count : Self.foldedPeople)) { person in
                    PersonRow(person: person) { editingPerson = PersonDraft(openID: person.id, isNew: false) }
                }
                // The fold switch and 添加… share the last row, so a long list costs no extra line.
                HStack {
                    if people.count > Self.foldedPeople {
                        FoldRow(hidden: people.count - Self.foldedPeople, unit: "人", expanded: $showAllPeople)
                    } else if !people.isEmpty {
                        Text("共 \(people.count) 人")
                            .font(.rowDetail)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("添加…") { editingPerson = PersonDraft(openID: "", isNew: true) }
                }
            } header: {
                Text("成员和权限")
            } footer: {
                Text("每人只能用勾选的功能。群里还要 @ 机器人才处理")
            }
            // Someone just added lands past the fold: unfold so they can be seen.
            .onChange(of: feishu.people.count) { old, new in
                if new > old, new > Self.foldedPeople { showAllPeople = true }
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
                LabeledContent {
                    Button("查看和修改…") { editingContext = true }
                } label: {
                    Text("提示词和上下文")
                    Text(chatContextNote)
                }
            }
            Section("最近通信") {
                if feishu.activity.isEmpty {
                    Text("还没有消息。连接后在飞书里私聊机器人，或在群里 @ 它")
                        .foregroundStyle(.secondary)
                } else {
                    let shown = min(feishu.activity.count, Self.shownActivity)
                    ForEach(feishu.activity.prefix(showAllActivity ? shown : Self.foldedActivity)) { entry in
                        ActivityRow(entry: entry, senderName: entry.senderID.flatMap(feishu.name(of:))) {
                            editingPerson = PersonDraft(openID: $0, isNew: true)
                        }
                    }
                    if shown > Self.foldedActivity {
                        FoldRow(hidden: shown - Self.foldedActivity, unit: "条", expanded: $showAllActivity)
                    }
                }
            }
        }
        .sheet(isPresented: $editingCredentials) {
            FeishuCredentialsEditor(feishu: feishu, appID: appID)
        }
        .sheet(item: $editingPerson) { draft in
            PersonEditor(feishu: feishu, draft: draft)
        }
        .sheet(isPresented: $editingChat) {
            ChatEndpointEditor(chat: feishu.chat)
        }
        .sheet(isPresented: $editingContext) {
            ChatContextEditor(chat: feishu.chat)
        }
    }

    // MARK: Small talk

    private var chatToggleNote: String {
        if chatEnabled && !feishu.chat.isConfigured { return "先填写模型接口，填好之前照旧回指令列表" }
        return "不是指令、也没有 MR 链接的话交给模型回答，原文会发到下面的接口。关着时回指令列表"
    }

    private var chatContextNote: String {
        let chat = feishu.chat
        let memory = chat.rounds == 0 ? "不记上下文" : "记住最近 \(chat.rounds) 轮"
        return (chat.prompts.custom.isEmpty ? "默认提示词" : "改过 \(chat.prompts.custom.count) 段提示词") + " · \(memory) · 没有开启工具"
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
                    // Admins only, each in a direct chat: sessions are private.
                    Picker("发到", selection: Binding(get: { target }, set: { feishu.setTarget($0) })) {
                        ForEach(destinations, id: \.self) { destination in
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
                Text("先在成员的「编辑…」里打开「管理员」。会话提醒只私聊发给管理员")
            } else {
                Text("会话提醒和窗口里发起的审查结果私聊发给这位管理员，不发到群里。在飞书里发的指令和审查，回复在原消息下面")
            }
        }
    }
}

/// Someone on the list: the name and what they may do, two lines; the open_id is in the
/// hover help and the sheet. An info button opens the sheet, as System Settings' user rows do.
private struct PersonRow: View {
    let person: FeishuChannel.Person
    let edit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if person.name.isEmpty {
                    OpenIDText(id: person.id)
                } else {
                    Text(person.name).help(person.id)
                }
                Text((person.isAdmin ? "管理员，可看会话 · " : "") + PersonEditor.permissionSummary(person.capabilities))
                    .font(.rowDetail)
                    .foregroundStyle(person.effective.isEmpty ? Color.bellRed : .secondary)
                    .help(RemoteCapability.summary(person.effective))
            }
            Spacer(minLength: 8)
            Button(action: edit) {
                Image(systemName: "info.circle")
            }
            .buttonStyle(.borderless)
            .help("编辑成员")
            .accessibilityLabel(person.name.isEmpty ? "编辑成员" : "编辑 \(person.name)")
        }
    }
}

/// Someone who clicked 申请开通: who, when, and the answer. A role grants its permissions.
private struct AccessRequestRow: View {
    let request: AccessRequest
    let decide: (RemoteRole?) -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(request.displayName) 申请开通")
                Text(request.requestedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                if let problem = request.nameProblem {
                    Text("没查到名字：\(problem)。飞书里的审批卡片会自己显示名字")
                        .font(.rowDetail)
                        .foregroundStyle(Color.bellRed)
                        .fixedSize(horizontal: false, vertical: true)
                }
                OpenIDText(id: request.openID)
            }
            Spacer(minLength: 8)
            Button("拒绝") { decide(nil) }
            Menu("同意…") {
                ForEach(RemoteRole.allCases) { role in
                    Button("\(role.title)：\(RemoteCapability.summary(role.capabilities))") { decide(role) }
                }
            }
            .fixedSize()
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

/// Which person the sheet opens with, and whether they are new.
private struct PersonDraft: Identifiable {
    let openID: String
    let isNew: Bool
    var id: String { openID + (isNew ? "#new" : "") }
}

/// Adds someone, or changes someone on the list: name, and what they may do. A new person
/// starts with nothing ticked; a role fills the boxes, which can be tuned after. The name
/// is looked up in Feishu's contact directory as soon as the open_id is there; it can be
/// typed when the lookup has nothing.
private struct PersonEditor: View {
    let feishu: FeishuChannel
    let isNew: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var openID: String
    @State private var name: String
    @State private var capabilities: Set<RemoteCapability>
    @State private var isAdmin: Bool
    /// The last name Feishu gave: while the field still holds it, a new lookup may replace it.
    @State private var foundName: String?
    @State private var lookup: (text: String, failed: Bool)?

    init(feishu: FeishuChannel, draft: PersonDraft) {
        self.feishu = feishu
        isNew = draft.isNew
        let person = draft.isNew ? nil : feishu.people.first { $0.id == draft.openID }
        _openID = State(initialValue: draft.openID)
        _name = State(initialValue: person?.name ?? "")
        _capabilities = State(initialValue: person?.capabilities ?? RemoteRole.initial)
        _isAdmin = State(initialValue: person?.isAdmin ?? false)
    }

    /// `开发` when a role matches exactly, else the list: `审查代码 · 闲聊`. The sheet shows the boxes.
    static func permissionSummary(_ capabilities: Set<RemoteCapability>) -> String {
        guard !capabilities.isEmpty else { return "没有勾选其他权限" }
        return RemoteRole.matching(capabilities)?.title ?? RemoteCapability.summary(capabilities)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(isNew ? "添加成员" : "编辑成员").font(.headline).padding(.top, 16)
            Form {
                Section {
                    if isNew {
                        TextField("open_id", text: $openID, prompt: Text("ou_ 开头"))
                    } else {
                        LabeledContent("open_id") { OpenIDText(id: openID) }
                    }
                    TextField("名字", text: $name, prompt: Text("查不到时自己填"))
                } footer: {
                    if isNew || lookup != nil {
                        Text(lookup?.text ?? "open_id 在「最近通信」里能看到。每个飞书应用看到的 open_id 都不一样")
                            .font(.caption)
                            .foregroundStyle(lookup?.failed == true ? Color.bellRed : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Section {
                    Picker("角色", selection: roleBinding) {
                        Text("自定义").tag(RemoteRole?.none)
                        ForEach(RemoteRole.allCases) { role in
                            Text(role.title).tag(RemoteRole?.some(role))
                        }
                    }
                    ForEach(RemoteCapability.grantable, id: \.self) { capability in
                        Toggle(isOn: binding(for: capability)) {
                            Text(capability.title)
                            Text(note(for: capability))
                        }
                    }
                } header: {
                    Text("权限")
                } footer: {
                    Text("角色只是一组预设的勾选，选完还能单独调整；以后改角色的定义不会影响已经加的人")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    Toggle(isOn: $isAdmin) {
                        Text("管理员")
                        Text("能在私聊里查看会话和任务状态、收会话提醒，也负责审批别人的申请开通")
                    }
                } footer: {
                    Text("会话是私密的：只有管理员能看，而且只在私聊里出现，群里发指令也会改为私聊回复")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !isNew, let granted = feishu.documentGrants.grantedAt[openID] {
                    Section {
                        LabeledContent("读文档授权") {
                            HStack {
                                Text(granted.formatted(date: .abbreviated, time: .shortened) + " 授权")
                                    .foregroundStyle(.secondary)
                                Button("撤销") { feishu.documentGrants.remove(openID) }
                            }
                        }
                    } footer: {
                        Text("机器人没权限的文档，会用这个人自己的身份读，只在他本人提问时用。撤销会删掉这台 Mac 上存的授权")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                if !isNew {
                    // No confirmation: adding them again undoes it.
                    Button("移除成员", role: .destructive) {
                        feishu.remove(openID)
                        dismiss()
                    }
                }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "添加" : "保存") {
                    feishu.allow(openID, name: name, capabilities: capabilities, isAdmin: isAdmin)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedID.isEmpty || (capabilities.isEmpty && !isAdmin))
                .help(capabilities.isEmpty && !isAdmin ? "至少勾选一项权限，或设为管理员" : "")
            }
            .padding(16)
        }
        .frame(width: SettingsWindowController.minContentWidth)
        .task(id: trimmedID) { await lookUp() }
    }

    private var roleBinding: Binding<RemoteRole?> {
        Binding(get: { RemoteRole.matching(capabilities) }, set: { role in
            if let role { capabilities = role.capabilities }
        })
    }

    private func binding(for capability: RemoteCapability) -> Binding<Bool> {
        Binding(get: { capabilities.contains(capability) }, set: { on in
            if on { capabilities.insert(capability) } else { capabilities.remove(capability) }
        })
    }

    /// The capability's note, and a hint when the feature behind it is off.
    private func note(for capability: RemoteCapability) -> String {
        if capability == .chat, !feishu.chat.isActive { return capability.note + "。闲聊还没开启，开启后才生效" }
        return capability.note
    }

    private var trimmedID: String { openID.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Waits for typing to pause, then asks Feishu. A typed name is kept.
    private func lookUp() async {
        guard isNew, trimmedID.hasPrefix("ou_"), trimmedID.count > 10 else {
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
