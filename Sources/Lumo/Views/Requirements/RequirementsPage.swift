import AppKit
import BellCore
import BellUI
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

/// What the 需求 page asks of the panel: Claude sessions for plans and bugs.
struct RequirementActions {
    /// A new session on the requirement in a checkout of the project, or in a folder picked
    /// when nil, told what was wrong with the last plan when there is feedback.
    let analyze: (_ requirement: UUID, _ project: String?, _ feedback: String?) -> Void
    /// 整理成需求: the requirement made from the words at once, nil when Claude cannot run;
    /// Claude writes it up in the background.
    let tidy: (_ words: String) -> UUID?
    let retryTidying: (UUID) -> Void
    /// Back to the session while it runs, resumed in a terminal after.
    let resume: (RequirementSession) -> Void
    /// 转成需求: a requirement from what was said in a session.
    let fromSession: (Session, Requirement.Kind) -> Void
    /// 加入需求: the session's discussion becomes the requirement's plan.
    let join: (Session, UUID) -> Void
    let open: (UUID) -> Void
}

/// The 需求 list's scope, grouping and search, kept by the panel while other pages are open.
struct RequirementListState {
    var scope: RequirementsPage.Scope = .open
    var grouping: RequirementsPage.Grouping = .progress
    var query = ""
}

/// 需求: what people asked for, each with where it came from. The list beside the open
/// requirement, split as the tasks page is; narrow, one at a time. New ones are handed to
/// Claude from the header's 整理成需求, or typed in, pasted, imported from files, or come
/// from Feishu.
struct RequirementsPage: View {
    let requirements: RequirementStore
    let intakes: RequirementIntakes
    let tasks: TaskStore
    let chat: FeishuChat
    let state: PanelState
    @Binding var selection: UUID?
    let openTask: (UUID) -> Void
    let actions: RequirementActions
    /// Where a plan session can start, latest first.
    let projects: [ProjectEntry]
    /// Whether a session is running now.
    let isLive: (String) -> Bool

    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @State private var composing: Composer?
    /// Narrow, the row ↑ ↓ are on, opened with Return; beside the detail it is the selection.
    @State private var highlighted: UUID?
    /// Files 从文件导入 left out, not being UTF-8 text.
    @State private var skippedFiles: [String] = []
    @Environment(\.presentOpenPanel) private var presentOpenPanel
    /// The list's width, dragged at the divider and kept across launches.
    @AppStorage("requirements.listWidth") private var listWidth: Double = Self.defaultListWidth

    private var scope: Scope {
        get { state.requirementList.scope }
        nonmutating set { state.requirementList.scope = newValue }
    }
    private var grouping: Grouping { state.requirementList.grouping }
    private var query: String { state.requirementList.query }

    /// Which requirements the list shows.
    enum Scope: String, CaseIterable, Identifiable {
        case open, drafts, closed, all

        var id: String { rawValue }

        var title: String {
            switch self {
            case .open: "进行中"
            case .drafts: "草稿"
            case .closed: "已关闭"
            case .all: "全部"
            }
        }

        func includes(_ status: Requirement.Status) -> Bool {
            switch self {
            case .open: status.isOpen
            case .drafts: status == .draft
            case .closed: status == .done || status == .rejected || status == .withdrawn
            case .all: true
            }
        }
    }

    /// How the list is split into sections.
    enum Grouping: String, CaseIterable, Identifiable {
        case progress, reporter, source, kind

        var id: String { rawValue }

        var title: String {
            switch self {
            case .progress: "按进度"
            case .reporter: "按提出人"
            case .source: "按来源"
            case .kind: "按类型"
            }
        }
    }

    enum Composer: String, Identifiable {
        case manual, paste
        var id: String { rawValue }
    }

    /// Narrower than this, the list and the requirement take turns.
    private static let splitWidth: CGFloat = 640
    /// Wider than the task list's: a row holds the code and the stage beside the title.
    private static let defaultListWidth: Double = 320

    var body: some View {
        GeometryReader { geometry in
            let narrow = geometry.size.width < Self.splitWidth
            VStack(spacing: 0) {
                if let failure = requirements.saveFailure { saveFailureBar(failure) }
                if narrow {
                    if let requirement = selected {
                        VStack(alignment: .leading, spacing: 0) {
                            Button { selection = nil } label: { Label("全部需求", systemImage: "chevron.left") }
                                .buttonStyle(.borderless)
                                .padding(.horizontal, BellLayout.inset)
                                .padding(.vertical, 8)
                            detail(requirement)
                        }
                    } else {
                        list
                    }
                } else {
                    HStack(spacing: 0) {
                        list.frame(width: CGFloat(TaskSplitLayout.clamped(listWidth, total: Double(geometry.size.width))))
                        SplitDivider(listWidth: $listWidth, total: geometry.size.width, defaultWidth: Self.defaultListWidth,
                                     listName: "需求列表")
                        if let requirement = selected {
                            detail(requirement)
                        } else {
                            emptyDetail
                        }
                    }
                }
            }
            .onChange(of: narrow, initial: true) { _, narrow in state.requirementsNarrow = narrow }
        }
        .onChange(of: state.requirementComposerRequest) { _, _ in composing = .manual }
        .alert("有 \(skippedFiles.count) 个文件没有导入", isPresented: Binding(get: { !skippedFiles.isEmpty },
                                                                       set: { if !$0 { skippedFiles = [] } })) {
            Button("好") {}
        } message: {
            Text(skippedFiles.joined(separator: "、") + " 不是 UTF-8 编码的文本。另存为 UTF-8 后再导入")
        }
        .sheet(item: $composing) { composer in
            switch composer {
            case .manual:
                ManualRequirementSheet(draft: Bindable(state).requirementDrafts.manual) { draft, reporter in
                    let requirement = requirements.add(draft, reporter: reporter, source: manualSource(reporter: reporter, title: nil),
                                                       original: nil, actor: RequirementStore.me, event: "手工录入")
                    show(requirement)
                }
            case .paste:
                PasteRequirementSheet(chat: chat, draft: Bindable(state).requirementDrafts.paste) { drafts, text, reporter, tidied in
                    var first: Requirement?
                    for draft in drafts {
                        let requirement = requirements.add(draft, reporter: reporter,
                                                           source: manualSource(reporter: reporter, title: "粘贴的文字"),
                                                           original: text, actor: RequirementStore.me,
                                                           event: tidied ? "粘贴导入，模型整理" : "粘贴导入")
                        first = first ?? requirement
                    }
                    if let first { show(first) }
                }
            }
        }
    }

    /// A write to the requirement folders that failed, with the way to try again: until
    /// then the edits are only in memory. Drawn as on the tasks page.
    private func saveFailureBar(_ failure: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            InlineError(failure)
            Spacer(minLength: 8)
            Button("重试") { requirements.saveNow() }
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.bellRed.opacity(0.08))
    }

    private func count(_ scope: Scope) -> Int {
        requirements.requirements.count { scope.includes($0.status) }
    }

    private var selected: Requirement? {
        selection.flatMap(requirements.requirement)
    }

    private func stage(_ requirement: Requirement) -> RequirementStage {
        RequirementWork.stage(of: requirement, requirements: requirements, tasks: tasks)
    }

    /// The requirements the scope and the search let through, in sections, those waiting
    /// on the user first in each, then the latest changed.
    private var sections: [(title: String, rows: [Requirement])] {
        let stages = Dictionary(requirements.requirements.map { ($0.id, stage($0)) }, uniquingKeysWith: { first, _ in first })
        let rows = requirements.requirements
            .filter { scope.includes($0.status) && RequirementWork.matches($0, query) }
            .sorted { left, right in
                let (leftWaits, rightWaits) = (stages[left.id]?.waitsForMe == true, stages[right.id]?.waitsForMe == true)
                return leftWaits != rightWaits ? leftWaits : left.updatedAt > right.updatedAt
            }
        let keyed = rows.map { (section(of: $0, stage: stages[$0.id] ?? .triage), $0) }
        var order: [(rank: Int, title: String)] = []
        var groups: [String: [Requirement]] = [:]
        for ((rank, title), requirement) in keyed {
            if groups[title] == nil { order.append((rank, title)) }
            groups[title, default: []].append(requirement)
        }
        return order.sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            .map { ($0.title, groups[$0.title] ?? []) }
    }

    /// Which section a requirement goes in, and where that section sits.
    private func section(of requirement: Requirement, stage: RequirementStage) -> (Int, String) {
        switch grouping {
        case .progress:
            if stage.waitsForMe { return (0, "等我处理") }
            switch stage {
            case .draft: return (2, "草稿")
            case .done, .rejected, .withdrawn: return (3, "已关闭")
            default: return (1, "在进行")
            }
        case .reporter:
            let name = requirement.reporter?.name.trimmingCharacters(in: .whitespaces) ?? ""
            return name.isEmpty ? (1, "没写提出人") : (0, name)
        case .source:
            return requirement.sources.first.map { (0, $0.summary) } ?? (1, "没有来源")
        case .kind:
            return (Requirement.Kind.allCases.firstIndex(of: requirement.kind) ?? 0, requirement.kind.title)
        }
    }

    // MARK: List

    private var list: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("显示", selection: Bindable(state).requirementList.scope) {
                    ForEach(Scope.allCases) { scope in
                        Text("\(scope.title)  \(count(scope))").tag(scope)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .help("按状态筛选")
                Picker("分组", selection: Bindable(state).requirementList.grouping) {
                    ForEach(Grouping.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .help("列表怎么分组")
                Spacer(minLength: 0)
                newMenu
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            searchField
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            Divider()
            let sections = sections
            if sections.isEmpty {
                ScrollView {
                    emptyList.fillsPane()
                }
            } else {
                rows(sections)
            }
        }
    }

    /// Each section's rows on a card of their own, parted by hairlines, as the task list.
    /// ↑ ↓ move along them, across sections; narrow, Return opens the one reached.
    private func rows(_ sections: [(title: String, rows: [Requirement])]) -> some View {
        let ids = sections.flatMap { $0.rows.map(\.id) }
        let narrow = state.requirementsNarrow
        let current = narrow ? highlighted : selection
        return ScrollViewReader { proxy in
            ScrollView {
                TimelineView(.everyMinute) { context in
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(sections, id: \.title) { section in
                            sectionHeader(section.title, count: section.rows.count)
                            VStack(spacing: 0) {
                                ForEach(section.rows) { requirement in
                                    if requirement.id != section.rows.first?.id {
                                        CardDivider(leading: BellLayout.rowInset + 8)
                                    }
                                    RequirementRow(requirement: requirement, stage: stage(requirement),
                                                   intake: intakes.phase(of: requirement.id),
                                                   picked: requirement.id == selection, now: context.date) {
                                        highlighted = requirement.id
                                        selection = requirement.id
                                        if !narrow { listFocused = true }
                                    }
                                    .modifier(ListRowFocus(focused: listFocused && requirement.id == current,
                                                           radius: BellLayout.rowRadius + 2))
                                    .padding(.horizontal, BellLayout.rowInset)
                                    .id(requirement.id)
                                }
                            }
                            .padding(.vertical, BellLayout.rowInset)
                            .modifier(SessionGroupSurface())
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 12)
                }
            }
            .background(alignment: .topLeading) {
                ListKeyboardTarget(enabled: !ids.isEmpty)
                    .focused($listFocused)
                    .accessibilityLabel("需求列表")
                    .accessibilityHint(narrow ? "用上下方向键选择需求，回车打开" : "用上下方向键选择需求")
                    .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                        guard listFocused, press.modifiers.isEmpty, !ids.isEmpty else { return .ignored }
                        let index = current.flatMap(ids.firstIndex(of:))
                        let next = index.map { min(max($0 + (press.key == .upArrow ? -1 : 1), 0), ids.count - 1) }
                            ?? (press.key == .upArrow ? ids.count - 1 : 0)
                        highlighted = ids[next]
                        if !narrow { selection = ids[next] }
                        proxy.scrollTo(ids[next])
                        return .handled
                    }
                    .onKeyPress(keys: [.return], phases: .down) { press in
                        guard listFocused, narrow, press.modifiers.isEmpty, let highlighted, ids.contains(highlighted)
                        else { return .ignored }
                        selection = highlighted
                        return .handled
                    }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            SearchFieldIcon()
            TextField("搜索", text: Bindable(state).requirementList.query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .accessibilityLabel("搜索需求的编号、标题、内容或提出人")
            if !query.isEmpty {
                SearchClearButton {
                    state.requirementList.query = ""
                    searchFocused = true
                }
            }
        }
        .modifier(SearchFieldSurface(focused: searchFocused))
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.rowDetail).foregroundStyle(.secondary)
            Text("\(count)").font(.rowMeta.monospacedDigit()).foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }

    private var newMenu: some View {
        Menu {
            Button("手动填写…") { composing = .manual }
            Button("粘贴一段文字…") { composing = .paste }
            Button("从文件导入…") { importFiles() }
            Divider()
            Button("在访达中显示需求文件夹") { NSWorkspace.shared.open(requirements.folder) }
        } label: {
            Label("新建", systemImage: "plus")
        }
        .menuStyle(.button)
        .fixedSize()
        .help("自己录一条需求：手动填写、粘贴文字或从文件导入")
    }

    private var emptyList: some View {
        VStack(spacing: 8) {
            Text(!query.isEmpty ? "没有匹配的需求" : scope == .open ? "没有进行中的需求" : "这里还没有需求")
                .font(.rowTitle)
            Text("在下面写几句话、贴飞书链接，交给 Claude 整理成需求；或者用「新建」自己录。飞书里有「提需求」权限的人发「提需求 内容」，确认后也会出现在这里")
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 24)
    }

    private var emptyDetail: some View {
        VStack(spacing: 6) {
            Text("选一条需求查看").font(.rowTitle).foregroundStyle(.secondary)
            Text("每条都记着是谁、从哪、什么时候提的，原话也留着")
                .font(.rowDetail)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func detail(_ requirement: Requirement) -> some View {
        RequirementDetailView(requirement: requirement, requirements: requirements, intakes: intakes, tasks: tasks, chat: chat,
                              actions: actions, projects: projects, isLive: isLive,
                              openTask: openTask, openRequirement: { selection = $0 }) {
            selection = nil
        }
        .id(requirement.id)
    }

    // MARK: Adding

    private func show(_ requirement: Requirement) {
        if !scope.includes(requirement.status) { scope = .all }
        selection = requirement.id
    }

    private func manualSource(reporter: RequirementPerson?, title: String?) -> RequirementSource {
        RequirementSource(kind: .manual, capturedAt: Date(), capturedBy: RequirementStore.me, reporter: reporter, title: title)
    }

    /// Markdown or plain text files, one requirement each: the first heading or the file
    /// name as the title, the text kept as it was.
    /// Files that are not UTF-8 text are left out and named after.
    private func importFiles() {
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        picker.allowedContentTypes = [.plainText] + (UTType(filenameExtension: "md").map { [$0] } ?? [])
        picker.message = "选择 Markdown 或纯文本文件，每个文件导入成一条需求"
        picker.prompt = "导入"
        presentOpenPanel(picker) { urls in add(files: urls) }
    }

    private func add(files urls: [URL]) {
        var last: Requirement?
        var skipped: [String] = []
        for url in urls {
            guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
                skipped.append(url.lastPathComponent)
                continue
            }
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let source = RequirementSource(kind: .file, capturedAt: Date(), capturedBy: RequirementStore.me,
                                           title: url.lastPathComponent, details: ["sha256": hash, "path": url.path])
            last = requirements.add(.fromFile(name: url.lastPathComponent, text: text), reporter: nil, source: source,
                                    original: text, actor: RequirementStore.me, event: "从文件 \(url.lastPathComponent) 导入")
        }
        if let last { show(last) }
        skippedFiles = skipped
    }
}

/// One line of the list: code, title and where it stands, then its kind, where it came
/// from, who and when.
private struct RequirementRow: View {
    let requirement: Requirement
    let stage: RequirementStage
    /// Claude still writing it up, or failed to.
    let intake: RequirementIntakes.Phase?
    let picked: Bool
    /// The minute the list was drawn, for the time since the last change.
    let now: Date
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(requirement.code)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text(requirement.title.isEmpty ? "未命名需求" : requirement.title)
                        .font(.rowTitle)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let intake {
                        Text(intake.title)
                            .font(.rowMeta)
                            .foregroundStyle(intake.failed ? Color.bellRed : .secondary)
                    } else {
                        RequirementStageTag(stage: stage, kind: requirement.kind)
                    }
                }
                HStack(spacing: 4) {
                    if let source = requirement.sources.first {
                        Image(systemName: source.kind.symbol)
                            .font(.system(size: 10))
                            .accessibilityHidden(true)
                    }
                    Text(meta)
                        .lineLimit(1)
                }
                .font(.rowMeta)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(picked ? BellLayout.selectionFill : .clear,
                        in: RoundedRectangle(cornerRadius: BellLayout.rowRadius, style: .continuous))
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.rowRadius))
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private var meta: String {
        let kind = requirement.kind == .feature ? nil : requirement.kind.title
        let source = requirement.sources.first?.summary
        let who = requirement.reporter.flatMap { $0.name.isEmpty ? nil : $0.name }
        // The list is sorted by the last change, so that is the time it shows.
        let when = now.relativeLabel(since: requirement.updatedAt) + "更新"
        return [kind, source, who, when].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Where a requirement stands as a lamp and a quiet word, drawn as a task's status:
/// amber while it waits on you, blue while a session or a task works on it, an empty ring
/// as a draft, green once finished, a cross once turned down or withdrawn.
struct RequirementStageTag: View {
    let stage: RequirementStage
    let kind: Requirement.Kind

    var body: some View {
        HStack(spacing: 4) {
            Group {
                switch stage {
                case .draft: Circle().strokeBorder(Color.secondary, lineWidth: 1)
                case .analyzing, .building: Circle().fill(Color.blueLamp)
                case .merged: Circle().strokeBorder(Color.greenLamp, lineWidth: 1.5)
                case .done: Circle().fill(Color.greenLamp)
                case .rejected, .withdrawn:
                    Image(systemName: "xmark")
                        .font(.system(size: 6, weight: .bold))
                        .foregroundStyle(Color.secondary)
                case .triage, .analysis, .review, .ready, .verifying: Circle().fill(Color.amberLamp)
                }
            }
            .frame(width: 6, height: 6)
            Text(stage.title(for: kind))
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// 整理成需求's popover: the words, the Feishu documents they name read with lark-cli,
/// and Claude writes the requirement up in the background.
struct RequirementAskPanel: View {
    let intakes: RequirementIntakes
    /// Takes the words; false keeps them in the field, when nothing was started.
    let send: (String) -> Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("整理成需求").font(.rowTitle)
            AskComposer(label: "整理成需求", prompt: "几句话加飞书链接",
                        help: "Claude 读你写的话和飞书文档，整理成一条需求",
                        text: Bindable(intakes).draft, send: send) { words in
                let documents = FeishuDocument.documentURLs(in: words).count
                Text(documents > 0 ? "飞书文档 \(documents) 篇，用 lark-cli 以你的身份读" : "整理好的需求是待评估，你看过再接受")
            }
        }
        .padding(16)
        .frame(width: 440)
    }
}
