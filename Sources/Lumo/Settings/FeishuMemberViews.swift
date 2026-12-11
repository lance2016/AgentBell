import BellCore
import BellUI
import SwiftUI

/// A member: the name and what they may do, two lines; the open_id is in the hover help.
/// An info button opens the editor, as System Settings' user rows do.
struct PersonRow: View {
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
                Text(Self.summary(person))
                    .font(.rowDetail)
                    .foregroundStyle(person.hasAccess ? .secondary : Color.bellRed)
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

    static func summary(_ person: FeishuChannel.Person) -> String {
        if person.isAdmin { return "管理员 · 全部功能" }
        let tools = person.tools.isEmpty ? [] : ["\(person.tools.count) 个自定义工具"]
        let parts = (person.capabilities.isEmpty ? [] : [RemoteCapability.summary(person.capabilities)]) + tools
        return parts.isEmpty ? "没有勾选功能" : parts.joined(separator: " · ")
    }
}

/// Someone who submitted 申请开通: the name they typed, what they want, when and why.
struct AccessRequestRow: View {
    let request: AccessRequest
    /// Already on the list, asking for one more feature: the name is the list's, not typed.
    let isMember: Bool
    /// The bot it came through, named only when there is more than one.
    let via: String?
    let refuse: () -> Void
    let approve: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(request.name)
                    Text(isMember ? "已在名单" : "自填").font(.rowDetail).foregroundStyle(.tertiary)
                }
                .help(request.openID)
                Text("想用 \(RemoteCapability.summary(request.capabilities))")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                if !request.reason.isEmpty {
                    Text("申请说明：\(request.reason)")
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text((via.map { "经 \($0) · " } ?? "") + request.requestedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.rowDetail)
                    .foregroundStyle(.tertiary)
                OpenIDText(id: request.openID)
            }
            Spacer(minLength: 8)
            // Neither button may shrink into "…": they are the two decisions on this row.
            Button("拒绝", action: refuse)
                .fixedSize()
            // Opens the sheet where features are ticked; the grant itself happens there.
            Button("审批", action: approve)
                .fixedSize()
                .help("打开后核对功能，再点「同意开通」")
        }
    }
}

/// An open_id: monospaced, muted, shortened in the middle, whole when selected or hovered.
struct OpenIDText: View {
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

/// One sheet for a member, opened either to change someone on the list or to agree to a
/// request: the name, the features ticked one by one, and whether they are an admin.
struct MemberEditor: View {
    enum Mode: Identifiable {
        case edit(String)
        case approve(AccessRequest)

        var id: String {
            switch self {
            case .edit(let openID): "edit-\(openID)"
            case .approve(let request): "approve-\(request.id)"
            }
        }
    }

    let feishu: FeishuChannel
    let mode: Mode

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var capabilities: Set<RemoteCapability>
    @State private var isAdmin: Bool
    /// The custom tools ticked for them.
    @State private var tools: Set<String>
    @State private var gone = false
    /// 撤销 is marked here and done by 保存, so 取消 still takes it back.
    @State private var revokingGrant = false
    @State private var confirmingRemoval = false

    init(feishu: FeishuChannel, mode: Mode) {
        self.feishu = feishu
        self.mode = mode
        switch mode {
        case .edit(let openID):
            let person = feishu.people.first { $0.id == openID }
            _name = State(initialValue: person?.name ?? "")
            _capabilities = State(initialValue: person?.capabilities ?? [])
            _isAdmin = State(initialValue: person?.isAdmin ?? false)
            _tools = State(initialValue: person?.tools ?? [])
        case .approve(let request):
            // Someone already on the list keeps their name, features and admin mark.
            let member = feishu.people.first { $0.id == request.openID && $0.bot == request.bot }
            _name = State(initialValue: member?.name ?? request.name)
            _capabilities = State(initialValue: (member?.capabilities ?? []).union(request.capabilities))
            _isAdmin = State(initialValue: member?.isAdmin ?? false)
            _tools = State(initialValue: member?.tools ?? [])
        }
    }

    /// The custom tools that can be ticked for a member: the ones not kept to admins.
    private var memberTools: [CustomTool] {
        feishu.tools.tools.filter { $0.effectiveAudience == .members }
    }

    private var openID: String {
        switch mode {
        case .edit(let id): id
        case .approve(let request): request.openID
        }
    }

    /// The bot this person talks to.
    private var botID: String {
        switch mode {
        case .edit(let id): feishu.people.first { $0.id == id }?.bot ?? ""
        case .approve(let request): request.bot
        }
    }

    private var isApproving: Bool {
        if case .approve = mode { return true }
        return false
    }

    var body: some View {
        // With custom tools to tick the sheet can outgrow the screen, so it scrolls.
        SettingsSheet(title: isApproving ? "同意开通" : "编辑成员", scrolls: !memberTools.isEmpty) {
            Section {
                TextField("名字", text: $name, prompt: Text("飞书里的名字"))
                LabeledContent("用户 ID") { OpenIDText(id: openID) }
                    .help("飞书的 open_id")
                if feishu.bots.count > 1, let bot = feishu.bot(botID) {
                    LabeledContent("机器人", value: bot.title)
                }
            } footer: {
                if case .approve(let request) = mode {
                    if !request.reason.isEmpty {
                        SheetNote("申请说明：\(request.reason)")
                    } else if feishu.people.contains(where: { $0.id == request.openID && $0.bot == request.bot }) {
                        SheetNote("已在名单，这次想加开：\(RemoteCapability.summary(request.capabilities))")
                    } else {
                        SheetNote("名字是对方自己填的，飞书里的审批卡片会显示对方的真实头像和姓名")
                    }
                }
            }
            Section {
                Toggle(isOn: $isAdmin) {
                    Text("管理员")
                    Text("在私聊里看会话和任务状态、收会话通知，并审批别人的申请")
                }
            }
            Section {
                ForEach(RemoteCapability.grantable, id: \.self) { capability in
                    Toggle(isOn: binding(for: capability)) {
                        Text(capability.title)
                        Text(note(for: capability))
                    }
                }
                .disabled(isAdmin)
            } header: {
                Text("功能")
            } footer: {
                if isAdmin { SheetNote("管理员有全部功能，以后新加的功能也会自动开启") }
            }
            if !memberTools.isEmpty {
                Section {
                    ForEach(memberTools) { tool in
                        Toggle(isOn: Binding(get: { isAdmin || tools.contains(tool.id) }, set: { on in
                            if on { tools.insert(tool.id) } else { tools.remove(tool.id) }
                        })) {
                            Text(tool.title)
                            Text(tool.trigger + (tool.isEnabled ? "" : "。这个工具现在关着")
                                + (tool.keyword.isEmpty && !capabilities.contains(.chat) && !isAdmin ? "。它没有关键词，要同时勾上「闲聊」才用得上" : ""))
                        }
                    }
                    .disabled(isAdmin)
                } header: {
                    Text("自定义工具")
                } footer: {
                    SheetNote("用的是这台 Mac 上你的 Claude Code。会执行命令的工具只有管理员能用，不在这里")
                }
            }
            if gone {
                Section { InlineError("这个申请已经在飞书里处理过了，结果见申请记录") }
            }
            if !isApproving, let granted = feishu.userGrants.grantedAt[openID] {
                Section {
                    LabeledContent("个人授权") {
                        HStack {
                            if revokingGrant {
                                Text("保存后撤销").foregroundStyle(.secondary)
                                Button("恢复") { revokingGrant = false }
                            } else {
                                Text(granted.formatted(date: .abbreviated, time: .shortened) + " 授权")
                                    .foregroundStyle(.secondary)
                                Button("撤销") { revokingGrant = true }
                            }
                        }
                    }
                } footer: {
                    SheetNote("用他自己的身份读机器人读不了的文档、看他的日程，只在他本人提问或收早报时用")
                }
            }
        } buttons: {
            if !isApproving {
                Button("移除成员…", role: .destructive) { confirmingRemoval = true }
            }
            Spacer()
            Button("取消", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(isApproving ? "同意开通" : "保存") { save() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled((capabilities.isEmpty && tools.isEmpty && !isAdmin) || gone)
                .help(capabilities.isEmpty && tools.isEmpty && !isAdmin ? "至少勾选一项功能，或设为管理员" : "")
        }
        .frame(height: memberTools.isEmpty ? nil : 680)
        .confirmationDialog("移除「\(name.isEmpty ? openID : name)」？", isPresented: $confirmingRemoval) {
            Button("移除", role: .destructive) {
                feishu.remove(openID)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("马上生效，对方再用要重新申请")
        }
    }

    private func save() {
        switch mode {
        case .edit:
            feishu.allow(openID, bot: botID, name: name, capabilities: capabilities, isAdmin: isAdmin, tools: tools)
            if revokingGrant { feishu.userGrants.remove(openID) }
        case .approve(let request):
            guard feishu.access.decide(request.id, granted: capabilities, name: name, isAdmin: isAdmin, tools: tools,
                                       by: AppBrand.displayName) else {
                gone = true
                return
            }
        }
        dismiss()
    }

    private func binding(for capability: RemoteCapability) -> Binding<Bool> {
        Binding(get: { isAdmin || capabilities.contains(capability) }, set: { on in
            if on { capabilities.insert(capability) } else { capabilities.remove(capability) }
        })
    }

    /// The capability's note, and a hint when the feature behind it is off.
    private func note(for capability: RemoteCapability) -> String {
        if capability == .chat, !feishu.chat.isActive { return capability.note + "。闲聊还没开启" }
        return capability.note
    }
}

/// Requests answered so far, newest first: who, what they got, who decided and when.
struct AccessHistorySheet: View {
    let access: RemoteAccess
    /// The bot whose requests these are.
    let bot: String

    @Environment(\.dismiss) private var dismiss
    @State private var confirmingClear = false

    var body: some View {
        let history = access.history.filter { $0.request.bot == bot }
        SettingsSheet(title: "申请记录", scrolls: true) {
            Section {
                if history.isEmpty {
                    Text("还没有处理过的申请").foregroundStyle(.secondary)
                }
                ForEach(history) { record in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(record.request.name).help(record.request.openID)
                            Text(record.granted == nil ? "已拒绝" : "已开通")
                                .font(.rowDetail)
                                .foregroundStyle(.secondary)
                        }
                        Text(Self.detail(record))
                            .font(.rowDetail)
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                SheetNote("最多留最近 \(RemoteAccess.historyLimit) 条，只存在这台 Mac 上")
            }
        } buttons: {
            Button("清空记录…", role: .destructive) { confirmingClear = true }
                .disabled(history.isEmpty)
            Spacer()
            Button("完成") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .frame(height: 480)
        .confirmationDialog("清空 \(history.count) 条申请记录？", isPresented: $confirmingClear) {
            Button("清空", role: .destructive) { access.clearHistory(bot: bot) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清空后找不回来，已开通的成员不受影响")
        }
    }

    static func detail(_ record: AccessRecord) -> String {
        let what = record.granted.map { $0.isEmpty ? "没有勾选功能" : RemoteCapability.summary($0) }
            ?? "想用 \(RemoteCapability.summary(record.request.capabilities))"
        return "\(what) · \(record.decidedBy) · \(record.decidedAt.formatted(date: .abbreviated, time: .shortened))"
    }
}
