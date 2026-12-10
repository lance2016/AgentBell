import AppKit
import BellCore
import BellUI
import SwiftUI

/// One requirement: its title, status and parts, edited in place; where it came from, with
/// the original words; the tasks made from it; and its history.
struct RequirementDetailView: View {
    let requirement: Requirement
    let requirements: RequirementStore
    let tasks: TaskStore
    let chat: FeishuChat
    let openTask: (UUID) -> Void
    /// After it is deleted.
    let closed: () -> Void

    @State private var tidying = false
    @State private var tidyFailure: String?
    @State private var confirmingDelete = false
    @State private var reading: RequirementSource?
    /// The task 取消关联… asks about.
    @State private var unlinking: DevTask?
    @State private var splitting = false
    @State private var splitTitle = ""

    private static let columnWidth: CGFloat = 720

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BellLayout.cardGap + 6) {
                header
                if requirement.needsTidying { tidyBanner }
                content
                reporterCard
                sourcesCard
                tasksCard
                historyCard
                footer
            }
            .frame(maxWidth: Self.columnWidth, alignment: .leading)
            .padding(BellLayout.inset + 4)
            .frame(maxWidth: .infinity)
        }
        .confirmationDialog("删除 \(requirement.code)？", isPresented: $confirmingDelete) {
            Button("移到废纸篓", role: .destructive) {
                requirements.remove(requirement.id)
                closed()
            }
        } message: {
            Text("需求文件夹会移到废纸篓，可以从那里放回来。关联的开发任务不受影响")
        }
        .sheet(item: $reading) { source in
            OriginalTextSheet(title: source.summary, text: requirements.original(of: source, in: requirement) ?? "")
        }
        .confirmationDialog("取消关联「\(unlinking?.title ?? "")」？",
                            isPresented: Binding(get: { unlinking != nil }, set: { if !$0 { unlinking = nil } }),
                            presenting: unlinking) { task in
            if task.isUntouched {
                Button("删除这个任务", role: .destructive) { tasks.remove(task.id) }
            }
            Button("只取消关联，任务留着") {
                requirements.unlink(task: task.id, title: task.title, from: requirement.id)
            }
            Button("取消", role: .cancel) {}
        } message: { task in
            Text(task.isUntouched
                 ? "这个任务还没有会话、问题和 MR。用不上就删掉，任务文件夹会移到废纸篓"
                 : "这个任务已经有会话、问题或 MR，这里只取消关联。要删除请到「开发任务」里删")
        }
        .alert("再拆一个任务", isPresented: $splitting) {
            TextField("任务名称", text: $splitTitle)
            Button("新建") { makeTask(title: splitTitle) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("新任务关联到 \(requirement.code)，需求的内容写进任务说明")
        }
    }

    private func change(_ edit: @escaping (inout Requirement) -> Void) {
        requirements.update(requirement.id) { current in
            var next = current
            edit(&next)
            return next
        }
    }

    // MARK: Header

    /// Asked for in Feishu: the reporter hears of status changes there.
    private var fromFeishu: Bool { requirement.reporter?.feishuOpenID?.isEmpty == false }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(requirement.code)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                if requirement.status == .draft {
                    Text("草稿：等提出人在飞书里确认")
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                    Button("直接提交") { requirements.setStatus(.new, of: requirement.id) }
                        .controlSize(.small)
                        .help("不等提出人，直接转成待评估。飞书卡片上再点提交会提示已经处理过")
                } else {
                    Picker("状态", selection: Binding(get: { requirement.status }, set: { status in
                        requirements.setStatus(status, of: requirement.id, reason: requirement.rejectReason)
                    })) {
                        ForEach(Requirement.Status.settable, id: \.self) { Text($0.title).tag($0) }
                    }
                    .fixedSize()
                    .help(fromFeishu ? "改成已接受、已完成或不做，30 秒后私聊告诉提出人；这期间改回去就不发" : "")
                }
                Picker("优先级", selection: Binding(get: { requirement.priority }, set: { priority in
                    change { $0 = $0.noting("优先级改为 \(priority.title)", by: RequirementStore.me); $0.priority = priority }
                })) {
                    ForEach(DevTask.Priority.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .fixedSize()
            }
            TextField("标题", text: Binding(get: { requirement.title }, set: { title in change { $0.title = title } }),
                      prompt: Text("一句话说清要什么"), axis: .vertical)
                .font(.system(size: 18, weight: .semibold))
                .textFieldStyle(.plain)
            if requirement.status == .rejected {
                TextField("不做的原因", text: Binding(get: { requirement.rejectReason },
                                                set: { reason in change { $0.rejectReason = reason } }),
                          prompt: Text(fromFeishu ? "会一起发给提出人，比如：重复、以后再说" : "比如：重复、不合理、以后再说"))
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    private var tidyBanner: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("还没整理成各个部分")
                Text(tidyFailure ?? (chat.isConfigured ? "让模型把原话分成背景、期望和验收标准，原话会保留在来源里"
                                                      : "在「设置 › 飞书机器人 › 闲聊」里配置模型接口后可以自动整理，也可以直接手动改"))
                    .font(.rowDetail)
                    .foregroundStyle(tidyFailure == nil ? Color.secondary : Color.bellRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if tidying {
                ProgressView().controlSize(.small)
            }
            Button("用模型整理") { Task { await tidy() } }
                .disabled(tidying || !chat.isConfigured)
            Button("已整理") { change { $0.needsTidying = false } }
                .help("不用模型，内容已经手动改好了")
        }
        .padding(12)
        .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func tidy() async {
        tidying = true
        tidyFailure = nil
        let sent = (requirement.title, requirement.body)
        let text = ([requirement.title] + RequirementBody.Field.allCases.map { requirement.body[$0] })
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        let result = await RequirementTidier.tidy(text, many: false, chat: chat)
        tidying = false
        guard let now = requirements.requirement(requirement.id), now.title == sent.0, now.body == sent.1 else {
            tidyFailure = "整理期间内容改过了，没有覆盖。要整理就再点一次"
            return
        }
        if let failure = result.failure {
            tidyFailure = "没能整理：\(failure)"
            return
        }
        let draft = result.drafts[0]
        change { requirement in
            requirement.title = draft.title
            requirement.body = draft.body
            if let priority = draft.priority { requirement.priority = priority }
            requirement.needsTidying = false
            requirement = requirement.noting("用模型整理", by: RequirementStore.me)
        }
    }

    // MARK: Body

    private var content: some View {
        RequirementCard(title: "内容") {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(RequirementBody.Field.allCases, id: \.self) { field in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(field.rawValue)
                            .font(.rowDetail)
                            .foregroundStyle(.secondary)
                        TextField(field.rawValue, text: Binding(get: { requirement.body[field] },
                                                                set: { text in change { $0.body[field] = text } }),
                                  prompt: Text(Self.prompt(field)), axis: .vertical)
                            .textFieldStyle(.plain)
                            .lineLimit(1...20)
                            .labelsHidden()
                    }
                    if field != RequirementBody.Field.allCases.last { CardDivider() }
                }
            }
            .padding(12)
        }
    }

    private static func prompt(_ field: RequirementBody.Field) -> String {
        switch field {
        case .background: "现在是什么情况，或者为什么要做"
        case .expectation: "希望变成什么样"
        case .acceptance: "怎样算做完"
        case .notes: "其他说明"
        }
    }

    private var reporterCard: some View {
        RequirementCard(title: "提出人") {
            HStack(spacing: 8) {
                TextField("提出人", text: Binding(get: { requirement.reporter?.name ?? "" }, set: { name in
                    change { requirement in
                        let trimmed = name.trimmingCharacters(in: .whitespaces)
                        if trimmed.isEmpty, requirement.reporter?.feishuOpenID == nil {
                            requirement.reporter = nil
                        } else {
                            requirement.reporter = RequirementPerson(name: name, feishuOpenID: requirement.reporter?.feishuOpenID)
                        }
                    }
                }), prompt: Text("谁提的"))
                    .textFieldStyle(.plain)
                    .labelsHidden()
                if requirement.reporter?.feishuOpenID != nil {
                    Text("飞书用户")
                        .font(.rowMeta)
                        .foregroundStyle(.secondary)
                        .help(requirement.reporter?.feishuOpenID ?? "")
                }
            }
            .padding(12)
        }
    }

    // MARK: Sources

    private var sourcesCard: some View {
        RequirementCard(title: "来源", count: requirement.sources.count) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(requirement.sources.enumerated()), id: \.element.id) { index, source in
                    if index > 0 { CardDivider(leading: 40) }
                    SourceRow(source: source, isFirst: index == 0,
                              hasOriginal: source.snapshot != nil) { reading = source }
                }
            }
        }
    }

    // MARK: Tasks

    /// The tasks it has now; a task deleted outside the app is left out.
    private var linkedTasks: [DevTask] {
        (requirements.requirement(requirement.id)?.taskIDs ?? requirement.taskIDs).compactMap(tasks.task)
    }

    private var tasksCard: some View {
        let linked = linkedTasks
        let candidates = tasks.tasks.filter { !$0.status.isClosed && !requirement.taskIDs.contains($0.id) }
        return RequirementCard(title: "开发任务", count: linked.isEmpty ? nil : linked.count) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(linked) { task in
                    HStack(spacing: 8) {
                        Button { openTask(task.id) } label: {
                            HStack(spacing: 8) {
                                Text(task.title).lineLimit(1)
                                Text(task.status.title).font(.rowMeta).foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("打开这个开发任务")
                        Button("取消关联…") { unlinking = task }
                            .buttonStyle(.borderless)
                            .font(.rowDetail)
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    CardDivider(leading: 12)
                }
                if requirement.waitsToBeClosed(given: linked) {
                    HStack(spacing: 8) {
                        Text("关联的任务都做完了")
                            .font(.rowDetail)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Button("标为已完成") { requirements.setStatus(.done, of: requirement.id) }
                            .help(fromFeishu ? "30 秒后私聊告诉提出人；这期间改回去就不发" : "")
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    CardDivider(leading: 12)
                }
                HStack(spacing: 8) {
                    if linked.isEmpty {
                        Button("转成开发任务") { makeTask(title: nil) }
                            .help("新建一个任务，需求的内容写进任务说明")
                    } else {
                        Button("再拆一个任务…") {
                            splitTitle = ""
                            splitting = true
                        }
                        .help("这条需求要分几块做时，再建一个任务")
                    }
                    Menu("关联到任务") {
                        ForEach(candidates) { task in
                            Button(task.title) {
                                requirements.link(task: task.id, title: task.title, to: requirement.id, made: false)
                            }
                        }
                    }
                    .fixedSize()
                    .disabled(candidates.isEmpty)
                    Spacer(minLength: 0)
                }
                .padding(12)
            }
        }
    }

    /// A task with its parts in the note under the requirement's code: named after the
    /// requirement when `title` is nil, which only the first task is, so a second click
    /// never makes a twin.
    private func makeTask(title: String?) {
        if title == nil, !linkedTasks.isEmpty { return }
        let name = title ?? (requirement.title.isEmpty ? requirement.code : requirement.title)
        guard let task = tasks.add(title: name) else { return }
        let parts = RequirementBody.Field.allCases.compactMap { field -> String? in
            let text = requirement.body[field].trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : "\(field.rawValue)：\(text)"
        }
        let note = (["需求 \(requirement.code)"] + parts).joined(separator: "\n\n")
        tasks.update(task.id) { current in
            var next = current
            next.note = note
            next.priority = requirement.priority
            return next
        }
        requirements.link(task: task.id, title: task.title, to: requirement.id, made: true)
    }

    // MARK: History

    private var historyCard: some View {
        RequirementCard(title: "记录") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(requirement.events.enumerated()), id: \.offset) { _, event in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(event.at.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute()))
                            .font(.rowTime)
                            .foregroundStyle(.secondary)
                        Text(event.by).font(.rowDetail).foregroundStyle(.secondary)
                        Text(event.text).font(.rowDetail).textSelection(.enabled)
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(12)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button("在访达中显示") {
                if let folder = requirements.folder(of: requirement.id) {
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                }
            }
            .disabled(requirements.folder(of: requirement.id) == nil)
            Spacer(minLength: 0)
            Button("删除…", role: .destructive) { confirmingDelete = true }
        }
        .buttonStyle(.borderless)
        .font(.rowDetail)
    }
}

/// A titled card on the requirement page.
struct RequirementCard<Content: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(title).font(.groupName)
                if let count {
                    Text("\(count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .accessibilityAddTraits(.isHeader)
            CardDivider()
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SessionGroupSurface())
    }
}

/// Where one source came from: kind and place, who and when, who recorded it, its own
/// details, and the way back to the original words or link.
private struct SourceRow: View {
    let source: RequirementSource
    let isFirst: Bool
    let hasOriginal: Bool
    let read: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: source.kind.symbol)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(source.summary)
                    if isFirst {
                        Text("最初来源").font(.rowMeta).foregroundStyle(.secondary)
                    }
                }
                Text(line)
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                ForEach(details, id: \.0) { key, value in
                    Text("\(key)：\(value)")
                        .font(.rowMeta)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            if hasOriginal {
                Button("查看原文", action: read)
            }
            if let link = source.link, let url = URL(string: link), url.scheme == "https" {
                Button("打开链接") { NSWorkspace.shared.open(url) }
            }
        }
        .padding(12)
    }

    /// 张三提出 · 机器人记录 · 12月10日 10:21
    private var line: String {
        let who = source.reporter.flatMap { $0.name.isEmpty ? nil : "\($0.name)提出" }
        let recorder = source.capturedBy.isEmpty ? nil : "\(source.capturedBy)记录"
        let when = source.capturedAt.formatted(.dateTime.month().day().hour().minute())
        return [who, recorder, when].compactMap { $0 }.joined(separator: " · ")
    }

    /// The kind's own facts, named for people where the name is known.
    private var details: [(String, String)] {
        let names = ["sha256": "SHA-256", "path": "文件位置", "chatID": "会话 ID", "messageID": "消息 ID",
                     "revision": "文档版本", "section": "章节"]
        let hidden: Set = ["chatKind", "sentAt"]
        return source.details.keys.sorted().filter { !hidden.contains($0) }.compactMap { key in
            source.details[key].map { (names[key] ?? key, $0) }
        }
    }
}

/// The words of a source as they were when it was recorded.
private struct OriginalTextSheet: View {
    let title: String
    let text: String

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Text("原文 · \(title)").font(.headline).padding(.top, 16).padding(.bottom, 12)
            ScrollView {
                Text(text.isEmpty ? "原文文件不见了" : text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .frame(minHeight: 160, maxHeight: 420)
            .background(BellLayout.insetFill)
            Divider()
            HStack {
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 520)
    }
}
