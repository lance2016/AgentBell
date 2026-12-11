import BellCore
import BellSupport
import Foundation
import Observation

/// 问 <项目>: questions typed in the popover of a project's header, answered by Claude reading
/// the code on this Mac. Kept only while LUMO runs: an answer worth keeping goes on in a
/// terminal or becomes a requirement.
@MainActor
@Observable
final class ProjectAsks {
    struct Ask: Identifiable, Equatable {
        enum State: Equatable {
            case running(since: Date)
            case answered(String)
            case failed(String)
        }

        let id = UUID()
        /// The project's root, where Claude reads and where a session goes on from the answer.
        let project: String
        let question: String
        var state: State
        /// Answered or failed while nobody looked: the header's bubble shows a dot.
        var unseen = false

        var isRunning: Bool {
            if case .running = state { return true }
            return false
        }
    }

    private(set) var asks: [Ask] = []
    /// What is typed but not sent, by project, kept while the popover is closed.
    var drafts: [String: String] = [:]
    /// What still reads, stopped when its question is closed.
    @ObservationIgnored private var runs: [UUID: Task<Void, Never>] = [:]
    /// Where Claude runs, one folder each.
    @ObservationIgnored private let root: URL

    init(root: URL = ProjectQuestion.checkoutsRoot) {
        self.root = root
    }

    /// The project's questions, oldest first.
    func asks(in project: String) -> [Ask] {
        asks.filter { $0.project == project }
    }

    func ask(_ question: String, in project: String, claude: URL) {
        let ask = Ask(project: project, question: question, state: .running(since: Date()))
        asks.append(ask)
        runs[ask.id] = Task {
            let state: Ask.State
            do {
                let answer = try await ProjectQuestion.answerLocally(question, project: URL(fileURLWithPath: project, isDirectory: true),
                                                                     claude: claude, root: root)
                state = .answered(answer)
            } catch {
                state = .failed(error.localizedDescription)
            }
            runs[ask.id] = nil
            guard !Task.isCancelled, let index = asks.firstIndex(where: { $0.id == ask.id }) else { return }
            asks[index].state = state
            asks[index].unseen = true
        }
    }

    /// Whether Claude is still reading for one of the project's questions.
    func isRunning(in project: String) -> Bool {
        asks.contains { $0.project == project && $0.isRunning }
    }

    func hasUnseen(in project: String) -> Bool {
        asks.contains { $0.project == project && $0.unseen }
    }

    /// The project's answers were looked at. Writes only when something changes, as it is
    /// called whenever the shown answers do.
    func markSeen(in project: String) {
        guard hasUnseen(in: project) else { return }
        asks = asks.map { ask in
            var seen = ask
            if seen.project == project { seen.unseen = false }
            return seen
        }
    }

    /// Closes the question, and stops Claude when it is still reading.
    func dismiss(_ id: UUID) {
        runs.removeValue(forKey: id)?.cancel()
        asks.removeAll { $0.id == id }
    }
}

/// 整理成需求: words typed in the 需求 page's header popover become a requirement at once,
/// kept as they were, then LUMO reads the Feishu documents they name and Claude writes the
/// requirement up in the background. What is running or failed is known only while LUMO
/// runs; after a restart the requirement still has its words and 用模型整理.
@MainActor
@Observable
final class RequirementIntakes {
    enum Phase: Equatable {
        case reading
        case writing
        case failed(String)

        var failed: Bool {
            if case .failed = self { return true }
            return false
        }

        /// Short, for the list's row.
        var title: String {
            switch self {
            case .reading: "读文档…"
            case .writing: "整理中…"
            case .failed: "没整理完"
            }
        }
    }

    private(set) var phases: [UUID: Phase] = [:]
    /// What is typed but not sent, kept while the popover is closed.
    var draft = ""
    @ObservationIgnored private var words: [UUID: String] = [:]
    /// The part of the words whose Feishu links are read; all of them unless said.
    @ObservationIgnored private var linkText: [UUID: String] = [:]
    @ObservationIgnored private var runs: [UUID: Task<Void, Never>] = [:]
    /// Where Claude runs, one folder each.
    @ObservationIgnored private let root: URL

    init(root: URL = RequirementIntake.workRoot) {
        self.root = root
    }
    /// Documents read already, so a retry reads only what failed.
    @ObservationIgnored private var documents: [UUID: [RequirementIntake.Document]] = [:]

    func phase(of id: UUID) -> Phase? { phases[id] }

    /// The requirement made from the words, already in the list while Claude writes it up.
    /// Only the links in `linksIn` are read when given: an answer's links are not asked for.
    @discardableResult
    func start(_ words: String, linksIn: String? = nil, requirements: RequirementStore, claude: URL) -> Requirement {
        let source = RequirementSource(kind: .manual, capturedAt: Date(), capturedBy: RequirementStore.me, title: "交给 Claude 整理")
        var draft = RequirementDraft.untidied(words)
        draft.title = RequirementIntake.provisionalTitle(words)
        let made = requirements.add(draft, reporter: nil, source: source, original: words,
                                    actor: RequirementStore.me, event: "交给 Claude 整理")
        self.words[made.id] = words
        linkText[made.id] = linksIn
        run(made.id, requirements: requirements, claude: claude)
        return made
    }

    func retry(_ id: UUID, requirements: RequirementStore, claude: URL) {
        guard case .failed? = phases[id], words[id] != nil else { return }
        run(id, requirements: requirements, claude: claude)
    }

    /// Stops showing a failure; the requirement stays as it is.
    func dismiss(_ id: UUID) {
        guard case .failed? = phases[id] else { return }
        forget(id)
    }

    /// The requirement is gone: whatever still reads or writes for it stops.
    func cancel(_ id: UUID) {
        runs[id]?.cancel()
        forget(id)
    }

    private func forget(_ id: UUID) {
        phases[id] = nil
        words[id] = nil
        linkText[id] = nil
        documents[id] = nil
        runs[id] = nil
    }

    private func run(_ id: UUID, requirements: RequirementStore, claude: URL) {
        guard let words = words[id], let before = requirements.requirement(id) else { return }
        let links = linkText[id] ?? words
        let root = root
        // Shown at once, before anything is awaited, so the row never looks finished.
        phases[id] = .writing
        runs[id] = Task {
            do {
                let read = try await readDocuments(in: links, for: id, requirements: requirements)
                phases[id] = .writing
                let draft = try await RequirementIntake.tidy(words: words, documents: read, claude: claude, root: root)
                try Task.checkCancellation()
                guard let now = requirements.requirement(id) else { return forget(id) }
                // What the user changed meanwhile is theirs: the write-up never overwrites it.
                guard now.title == before.title, now.body == before.body, now.kind == before.kind,
                      now.priority == before.priority else {
                    throw UserFacingError("整理期间内容改过了，没有覆盖")
                }
                requirements.update(id) { requirement in
                    var next = requirement
                    next.title = draft.title
                    next.body = draft.body
                    if let priority = draft.priority { next.priority = priority }
                    if let kind = draft.kind, next.kind != .supplement { next.kind = kind }
                    next.needsTidying = false
                    let documents = read.isEmpty ? "" : "，读了 \(read.count) 篇飞书文档"
                    return next.noting("Claude 整理完成\(documents)", by: RequirementStore.me)
                }
                forget(id)
            } catch {
                guard !Task.isCancelled else { return }
                guard requirements.requirement(id) != nil else { return forget(id) }
                phases[id] = .failed(error.localizedDescription)
            }
        }
    }

    /// Every Feishu document the words name, as the user, each kept as a source with its
    /// text. All must be read: a requirement written without one of them would mislead.
    private func readDocuments(in text: String, for id: UUID, requirements: RequirementStore) async throws
        -> [RequirementIntake.Document] {
        var read = documents[id] ?? []
        let missing = FeishuDocument.documentURLs(in: text).filter { url in !read.contains { $0.url == url } }
        guard !missing.isEmpty else { return read }
        phases[id] = .reading
        guard let larkCLI = await RequirementIntake.locateLarkCLI() else {
            throw UserFacingError("没找到 lark-cli，读不了飞书文档。装好后在终端运行 lark-cli auth login，再点重试")
        }
        for url in missing {
            let document = try await RequirementIntake.read(url, larkCLI: larkCLI)
            read.append(document)
            documents[id] = read
            requirements.addSource(RequirementSource(kind: .feishuDoc, capturedAt: Date(), capturedBy: RequirementStore.me,
                                                     title: document.title, link: url),
                                   original: document.text, to: id, actor: RequirementStore.me)
        }
        return read
    }
}
