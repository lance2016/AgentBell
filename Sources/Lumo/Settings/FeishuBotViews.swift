import BellCore
import BellUI
import SwiftUI

/// How a bot's state reads: the lamp, a title and a line under it.
@MainActor
enum BotStatusText {
    static func lamp(_ bot: FeishuBot) -> LampKind {
        switch bot.status {
        case .notConfigured, .disconnected: .faint
        case .connecting: .working
        case .connected: .completed
        case .failed: .failed
        }
    }

    static func title(_ bot: FeishuBot) -> String {
        switch bot.status {
        case .notConfigured: "未配置"
        case .disconnected: bot.isEnabled ? "未连接" : "已关闭"
        case .connecting(let attempt, _, _): attempt == 0 ? "连接中…" : "连接中断，正在重连"
        case .connected: "已连接"
        case .failed: "连接异常"
        }
    }

    /// The line under the title, and whether it is an error.
    static func detail(_ bot: FeishuBot) -> (text: String, isError: Bool)? {
        switch bot.status {
        case .notConfigured:
            return ("还没填 App Secret", false)
        case .disconnected:
            return (bot.isEnabled ? "没有连上，点「重试」" : "打开后连接，以后随 \(AppBrand.displayName) 启动自动连接", false)
        case .connecting(let attempt, let error, _):
            guard let error else { return nil }
            return ("\(error)，第 \(attempt) 次重试", false)
        case .connected(let since):
            let time = since.formatted(date: .omitted, time: .shortened)
            return (bot.info.map { "机器人「\($0.name)」· \(time) 起" } ?? "\(time) 起", false)
        case .failed(let reason):
            return (reason, true)
        }
    }

    /// Switched on but not connecting: failed for good, or the secret could not be read.
    static func needsRetry(_ bot: FeishuBot) -> Bool {
        guard bot.isEnabled, bot.isConfigured else { return false }
        switch bot.status {
        case .failed, .disconnected: return true
        default: return false
        }
    }
}

/// One bot in the list: the lamp, its name, how it is and how many people use it; requests
/// waiting, its switch, and a chevron. Everything but the switch opens its sheet.
struct BotRow: View {
    let bot: FeishuBot
    let members: Int
    let requests: Int
    let open: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: open) {
                HStack(spacing: 8) {
                    LampView(kind: BotStatusText.lamp(bot))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(bot.title)
                        // A failure can be long: two lines here, all of it on hover and in the sheet.
                        Text(detail)
                            .font(.rowDetail)
                            .foregroundStyle(failed ? Color.bellRed : .secondary)
                            .lineLimit(failed ? 2 : 1)
                            .truncationMode(.tail)
                            .help(detail)
                    }
                    Spacer(minLength: 8)
                    if requests > 0 {
                        Text("\(requests) 个申请").font(.rowDetail).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(bot.appID)
            Toggle("启用 \(bot.title)", isOn: Binding(get: { bot.isEnabled }, set: { bot.setEnabled($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(!bot.isEnabled && !bot.isConfigured)
            Button(action: open) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开 \(bot.title)")
        }
    }

    private var failed: Bool {
        if case .failed = bot.status { return true }
        return false
    }

    /// The state, and who uses it: 已连接 · 10:20 起 · 8 名成员.
    private var detail: String {
        // Feishu's own name for it, when the list shows the user's.
        var parts = bot.config.label.isEmpty ? [] : [bot.info?.name].compactMap { $0 }
        parts.append(BotStatusText.title(bot))
        if case .connected(let since) = bot.status {
            parts.append(since.formatted(date: .omitted, time: .shortened) + " 起")
        } else if case .failed(let reason) = bot.status {
            parts.append(reason)
        }
        parts.append(members == 0 ? "还没有成员" : "\(members) 名成员")
        return parts.joined(separator: " · ")
    }
}

/// One bot opened: its connection, name and credentials, its members and the requests it
/// answered. Changes take effect at once; removing the bot asks first.
struct BotSheet: View {
    let feishu: FeishuChannel
    let bot: FeishuBot

    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var member: MemberEditor.Mode?
    @State private var showingHistory = false
    @State private var showAllPeople = false
    @State private var confirmingRemoval = false

    private static let foldedPeople = 5

    var body: some View {
        let people = feishu.people(of: bot.appID)
        let history = feishu.access.history.filter { $0.request.bot == bot.appID }
        SettingsSheet(title: bot.title, scrolls: true) {
            Section("连接") {
                statusRow
                LabeledContent {
                    Button("更改…") { editing = true }
                } label: {
                    Text("名称和凭证")
                    Text("\(bot.appID) · " + (bot.hasSecret ? "Secret 已存入钥匙串" : "还没填写 App Secret"))
                }
            }
            Section {
                if people.isEmpty {
                    Text("还没有成员。同事私聊这个机器人会收到申请表").foregroundStyle(.secondary)
                }
                ForEach(people.prefix(showAllPeople ? people.count : Self.foldedPeople)) { person in
                    PersonRow(person: person) { member = .edit(person.id) }
                }
                if people.count > Self.foldedPeople {
                    FoldRow(hidden: people.count - Self.foldedPeople, unit: "人", expanded: $showAllPeople)
                }
                LabeledContent {
                    Button("查看…") { showingHistory = true }
                        .disabled(history.isEmpty)
                } label: {
                    Text("申请记录")
                    Text(history.isEmpty ? "还没有处理过的申请" : "处理过 \(history.count) 个申请")
                }
            } header: {
                Text("成员")
            } footer: {
                SheetNote("每人只能用勾选的功能，群里还要 @ 机器人。成员只认这个机器人：换了企业要在新机器人里重新申请")
            }
            // Someone just let in lands past the fold: unfold so they can be seen.
            .onChange(of: people.count) { old, new in
                if new > old, new > Self.foldedPeople { showAllPeople = true }
            }
        } buttons: {
            Button("删除机器人…", role: .destructive) { confirmingRemoval = true }
            Spacer()
            Button("完成") { dismiss() }
                .keyboardShortcut(.defaultAction)
                // Esc closes it too: changes here take effect at once, so there is nothing to cancel.
                .background {
                    Button("关闭") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .hidden()
                }
        }
        // No taller than the settings window at its smallest; the list scrolls.
        .frame(height: SettingsWindowController.minContentHeight)
        .sheet(isPresented: $editing) { BotEditor(feishu: feishu, bot: bot) }
        .sheet(item: $member) { MemberEditor(feishu: feishu, mode: $0) }
        .sheet(isPresented: $showingHistory) { AccessHistorySheet(access: feishu.access, bot: bot.appID) }
        .confirmationDialog("删除「\(bot.title)」？", isPresented: $confirmingRemoval) {
            Button("删除", role: .destructive) {
                feishu.removeBot(bot.appID)
                dismiss()
            }
        } message: {
            Text("会断开连接，并删掉它的 \(people.count) 名成员、他们的读文档授权、申请和钥匙串里的 App Secret")
        }
    }

    private var statusRow: some View {
        HStack(spacing: 8) {
            LampView(kind: BotStatusText.lamp(bot))
            VStack(alignment: .leading, spacing: 2) {
                Text(BotStatusText.title(bot))
                if let detail = BotStatusText.detail(bot) {
                    Text(detail.text)
                        .font(.rowDetail)
                        .foregroundStyle(detail.isError ? Color.bellRed : .secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if BotStatusText.needsRetry(bot) {
                Button("重试") { bot.connect() }
            }
            Toggle("启用", isOn: Binding(get: { bot.isEnabled }, set: { bot.setEnabled($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(!bot.isEnabled && !bot.isConfigured)
        }
    }
}

/// Adding a bot, or changing one's name and secret. The App ID is who the bot is: it is
/// typed once, when adding. A saved secret is never read back; left empty it is kept.
struct BotEditor: View {
    let feishu: FeishuChannel
    /// Nil when adding.
    let bot: FeishuBot?

    @Environment(\.dismiss) private var dismiss
    @State private var label: String
    @State private var appID = ""
    @State private var secret = ""
    @State private var error: String?

    init(feishu: FeishuChannel, bot: FeishuBot?) {
        self.feishu = feishu
        self.bot = bot
        _label = State(initialValue: bot?.config.label ?? "")
    }

    var body: some View {
        SettingsSheet(title: bot == nil ? "添加机器人" : "名称和凭证") {
            Section {
                TextField("名称", text: $label, prompt: Text("比如公司名，留空用飞书里的机器人名"))
                if let bot {
                    LabeledContent("App ID") {
                        Text(bot.appID).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                } else {
                    TextField("App ID", text: $appID, prompt: Text("cli_ 开头"))
                }
                SecureField("App Secret", text: $secret,
                            prompt: Text(bot?.hasSecret == true ? "已保存，留空不修改" : "必填"))
            } footer: {
                SheetNote("在飞书开放平台的应用页「凭证与基础信息」里。App Secret 只存在本机钥匙串。"
                    + "一个机器人对应一个飞书企业，名称用来在列表、待审批和「发到」里分清它们")
            }
            if let error {
                Section { InlineError(error) }
            }
        } buttons: {
            Spacer()
            Button("取消", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(bot == nil ? "添加" : "保存") { save() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
        }
    }

    private var canSave: Bool {
        let hasSecret = !secret.trimmingCharacters(in: .whitespaces).isEmpty
        guard let bot else { return !appID.trimmingCharacters(in: .whitespaces).isEmpty && hasSecret }
        return bot.hasSecret || hasSecret
    }

    private func save() {
        do {
            if let bot {
                try bot.saveSecret(secret)
                bot.rename(label)
            } else {
                try feishu.addBot(appID: appID, label: label, secret: secret)
            }
            secret = ""
            dismiss()
        } catch let problem as FeishuChannel.BotProblem {
            error = problem.errorDescription
        } catch {
            self.error = "没能存入钥匙串：\(FeishuChannel.describe(error))"
        }
    }
}
