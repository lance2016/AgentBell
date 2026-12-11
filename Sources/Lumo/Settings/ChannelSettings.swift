import BellCore
import BellUI
import SwiftUI

/// 飞书机器人, from who to what: the bots (one per company) and requests waiting for an
/// answer; everything the bot can do and who may use it, custom tools included; then what
/// each feature needs (the small-talk model, development from Feishu, the projects people
/// may ask about, how 催审查 finds reviewers); what is pushed comes last. A bot's connection, credentials and members
/// live in its own sheet, so one bot and five look the same. Members only ever come in
/// through 申请开通 in Feishu.
struct ChannelSettings: View {
    let feishu: FeishuChannel

    @AppStorage(FeishuChannel.Key.push) private var push = FeishuChannel.PushMode.away
    @AppStorage(FeishuChannel.Key.showContent) private var showContent = false
    @AppStorage(MorningBriefs.Key.auto) private var autoBrief = true
    @AppStorage(FeishuChat.Key.enabled) private var chatEnabled = false
    @State private var addingBot = false
    @State private var openBot: String?
    @State private var editingChat = false
    @State private var editingPrompts = false
    @State private var member: MemberEditor.Mode?
    @State private var showAllRequests = false
    /// A request about to be refused: the refusal reaches the person at once, so it asks first.
    @State private var refusing: AccessRequest?

    /// Rows shown while a list is folded; UI_DESIGN.md §6.
    private static let foldedRequests = 3

    var body: some View {
        Form {
            Section { SettingsPaneHeader(.channels) }
            botsSection
            if !feishu.access.pending.isEmpty { requestsSection }
            AbilitiesSection(feishu: feishu)
            chatSection
            DevSessionsSection(dev: feishu.dev, projects: feishu.questions.projects.count)
            QuestionProjectsSection(questions: feishu.questions)
            ChaseSection()
            pushSection
        }
        .sheet(isPresented: $addingBot) { BotEditor(feishu: feishu, bot: nil) }
        .sheet(item: Binding(get: { openBot.flatMap { feishu.bot($0) } }, set: { openBot = $0?.appID })) { BotSheet(feishu: feishu, bot: $0) }
        .sheet(item: $member) { MemberEditor(feishu: feishu, mode: $0) }
        .sheet(isPresented: $editingChat) { ChatEndpointEditor(chat: feishu.chat) }
        .sheet(isPresented: $editingPrompts) { ChatContextEditor(feishu: feishu) }
        .confirmationDialog("拒绝「\(refusing?.name ?? "")」的申请？",
                            isPresented: Binding(get: { refusing != nil }, set: { if !$0 { refusing = nil } }),
                            presenting: refusing) { request in
            Button("拒绝", role: .destructive) {
                feishu.access.decide(request.id, granted: nil, by: AppBrand.displayName)
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("对方会马上在飞书里收到拒绝的卡片")
        }
    }

    // MARK: Bots

    private var botsSection: some View {
        Section {
            if feishu.bots.isEmpty {
                Text("还没有机器人。在飞书开放平台建一个企业自建应用，再添加进来")
                    .foregroundStyle(.secondary)
            }
            ForEach(feishu.bots) { bot in
                BotRow(bot: bot, members: feishu.people(of: bot.appID).count,
                       requests: feishu.access.pending.filter { $0.bot == bot.appID }.count) { openBot = bot.appID }
            }
            HStack {
                Spacer()
                Button("添加机器人…") { addingBot = true }
            }
        } header: {
            Text("机器人")
        } footer: {
            if feishu.bots.count > 1 {
                Text("每个机器人连一个飞书企业，成员和申请各管各的；推送和闲聊共用")
            }
        }
    }

    // MARK: Requests

    private var requestsSection: some View {
        let requests = feishu.access.pending
        let many = feishu.bots.count > 1
        return Section {
            ForEach(requests.prefix(showAllRequests ? requests.count : Self.foldedRequests)) { request in
                AccessRequestRow(request: request,
                                 isMember: feishu.people.contains { $0.id == request.openID && $0.bot == request.bot },
                                 via: many ? feishu.bot(request.bot)?.title : nil) {
                    refusing = request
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
            let unattended = Set(requests.map(\.bot)).filter { bot in !feishu.people.contains { $0.bot == bot && $0.isAdmin } }
            if !unattended.isEmpty {
                Text("有的机器人还没有管理员，它收到的申请只会出现在这里。审批时打开「管理员」，以后的申请也会发到这位管理员的飞书")
            }
        }
    }

    // MARK: Push

    private var pushSection: some View {
        Section("推送") {
            LabeledContent {
                Picker("会话通知", selection: $push) {
                    ForEach(FeishuChannel.PushMode.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            } label: {
                Text("会话通知")
                Text("等你确认、出错、长回合做完时发卡片。离开电脑指 5 分钟没动或已锁屏")
            }
            if push != .off { targetRow }
            Toggle(isOn: $showContent) {
                Text("卡片里显示具体内容")
                Text("关着时只写项目、分支和状态")
            }
            Toggle(isOn: $autoBrief) {
                Text("工作日早上发早报")
                Text("按定时提醒里的上班时间私聊每位管理员：今天的会、待审的 MR、会话和需求。随时发「早报」也能看")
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
                Button("发送测试通知") { Task { await feishu.sendTest() } }
                    .disabled(feishu.sendingTest || target.flatMap(feishu.sender(for:))?.isConfigured != true)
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
        let custom = feishu.tools.tools.filter(\.isEnabled).count
        return "\(prompts) · \(RemoteChatTool.allCases.count) 个工具" + (custom == 0 ? "" : "，\(custom) 个自定义") + " · \(memory)"
    }

    private var chatEndpointNote: String {
        let chat = feishu.chat
        guard let endpoint = chat.endpoint else { return "OpenAI 兼容的接口：地址、模型和 API Key" }
        let host = endpoint.baseURL.host ?? endpoint.baseURL.absoluteString
        return "\(endpoint.model) · \(host) · " + (chat.hasKey ? "Key 已存入钥匙串" : "还没填写 API Key")
    }
}

/// A settings sheet: a title, a grouped form sized to its content, and a row of buttons.
struct SettingsSheet<Content: View, Buttons: View>: View {
    let title: String
    /// An identifier shown small after the title, such as a tool's function name.
    var code: String?
    var scrolls = false
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title).font(.headline)
                if let code {
                    Text(code).font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary).textSelection(.enabled)
                }
            }
            .padding(.top, 16)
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
