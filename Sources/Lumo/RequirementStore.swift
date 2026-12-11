import BellCore
import BellSupport
import Foundation
import Observation

/// The requirements, one folder each (see `RequirementArchive`). Edits land at once and are
/// written a moment later, so typing in a field saves once; quitting writes what is left.
/// Changes made to the folders outside the app are read back, except to a requirement with
/// edits not yet written, which the app's version wins.
@MainActor
@Observable
final class RequirementStore {
    private(set) var requirements: [Requirement] = []
    /// Each requirement's `plan.md`, by id, for those that have one. Read with the folders,
    /// so a plan a session writes shows as soon as it lands.
    private(set) var plans: [UUID: String] = [:]
    /// Why the last write failed, shown on the page; nil once everything is written.
    private(set) var saveFailure: String?

    @ObservationIgnored private let archive: RequirementArchive
    @ObservationIgnored private var stored: [UUID: StoredRequirement] = [:]
    @ObservationIgnored private var unsaved: Set<UUID> = []
    @ObservationIgnored private var highestNumber = 0
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private let log = AppLog("requirements")
    /// A requirement's status changed in the app: before and after.
    @ObservationIgnored var onStatusChange: ((_ before: Requirement, _ after: Requirement) -> Void)?
    private static let saveDelay: Duration = .milliseconds(500)

    /// 我 in a requirement's history.
    static let me = "我"
    /// 机器人 in a requirement's history and as a source's `capturedBy`.
    static let bot = "机器人"

    init(root: URL = RequirementArchive.defaultRoot) {
        archive = RequirementArchive(root: root)
    }

    /// Reads the folders, and with `watching` follows changes made outside the app. The
    /// watcher lives as long as the app; a store let go of earlier must not watch.
    func load(watching: Bool = true) {
        reload()
        guard watching else { return }
        try? FileManager.default.createDirectory(at: archive.root, withIntermediateDirectories: true)
        watcher = FolderWatcher(folder: archive.root) { [weak self] in self?.reload() }
    }

    func requirement(_ id: UUID) -> Requirement? {
        requirements.first { $0.id == id }
    }

    func requirement(number: Int) -> Requirement? {
        requirements.first { $0.number == number }
    }

    /// The requirement a Feishu card was about.
    func requirement(card messageID: String) -> Requirement? {
        requirements.first { $0.cardMessageIDs.contains(messageID) }
    }

    func requirements(linkedTo taskID: UUID) -> [Requirement] {
        requirements.filter { $0.taskIDs.contains(taskID) }
    }

    func requirements(withSession sessionID: String) -> [Requirement] {
        requirements.filter { $0.sessions.contains { $0.id == sessionID } }
    }

    /// The supplements written for it, oldest first.
    func supplements(of id: UUID) -> [Requirement] {
        requirements.filter { $0.parentID == id }
    }

    func plan(of id: UUID) -> String? { plans[id] }

    /// Where its plan is, or is to be written.
    func planURL(of id: UUID) -> URL? {
        requirement(id).map { (folder(of: id) ?? archive.folder(for: $0.number)).appendingPathComponent(RequirementArchive.planName) }
    }

    /// How many wait to be looked at, for the sidebar.
    var newCount: Int { requirements.count { $0.status == .new } }

    var folder: URL { archive.root }

    func folder(of id: UUID) -> URL? { stored[id]?.folder }

    // MARK: Adding

    /// A new requirement from a draft, with its source and the original words kept beside it.
    @discardableResult
    func add(_ draft: RequirementDraft, status: Requirement.Status = .new, parent: UUID? = nil, reporter: RequirementPerson?,
             source: RequirementSource, original: String?, actor: String, event: String) -> Requirement {
        do {
            highestNumber = try archive.takeNumber(after: highestNumber)
        } catch {
            log.error("keeping the requirement counter failed: \(String(describing: error))")
            highestNumber += 1
        }
        let now = Date()
        var requirement = Requirement(number: highestNumber, title: draft.title, body: draft.body,
                                      kind: parent == nil ? draft.kind ?? .feature : .supplement, parentID: parent,
                                      status: status,
                                      priority: draft.priority ?? .p2, reporter: reporter,
                                      needsTidying: draft.needsTidying, createdAt: now)
        requirement.sources = [keeping(original, for: source, of: requirement.number, index: 1)]
        requirement = requirement.noting(event, by: actor, at: now)
        requirements.append(requirement)
        markUnsaved(requirement.id)
        return requirement
    }

    /// One more place the same requirement came from.
    func addSource(_ source: RequirementSource, original: String?, to id: UUID, actor: String) {
        guard let current = requirement(id) else { return }
        let kept = keeping(original, for: source, of: current.number, index: current.sources.count + 1)
        update(id) { requirement in
            var next = requirement
            next.sources.append(kept)
            return next.noting("加了来源：\(kept.summary)", by: actor)
        }
    }

    /// Feishu documents a session is to read into the requirement: each a source whose text
    /// the session keeps in the file named here. Links it already has are left out.
    func addDocuments(_ urls: [String], to id: UUID) -> [IntakeBrief.Document] {
        var documents: [IntakeBrief.Document] = []
        // The same document by its token, however its link was written.
        let same = { (left: String?, right: String) in
            left == right || (left.flatMap { try? FeishuDocument.link($0) }).map { $0 == (try? FeishuDocument.link(right)) } == true
        }
        for url in urls {
            guard let current = requirement(id), !current.sources.contains(where: { same($0.link, url) }) else { continue }
            let file = RequirementArchive.snapshotName(index: current.sources.count + 1, kind: .feishuDoc)
            let source = RequirementSource(kind: .feishuDoc, capturedAt: Date(), capturedBy: Self.me, link: url, snapshot: file)
            addSource(source, original: nil, to: id, actor: Self.me)
            documents.append(IntakeBrief.Document(url: url, file: file))
        }
        return documents
    }

    private func keeping(_ original: String?, for source: RequirementSource, of number: Int, index: Int) -> RequirementSource {
        guard let original, !original.isEmpty else { return source }
        var next = source
        do {
            next.snapshot = try archive.writeSnapshot(original, of: number, index: index, kind: source.kind)
        } catch {
            log.error("keeping the original of \(Requirement.code(number)) failed: \(String(describing: error))")
        }
        return next
    }

    func original(of source: RequirementSource, in requirement: Requirement) -> String? {
        source.snapshot.flatMap { archive.snapshot($0, of: requirement.number) }
    }

    // MARK: Changing

    func update(_ id: UUID, _ change: (Requirement) -> Requirement) {
        guard let index = requirements.firstIndex(where: { $0.id == id }) else { return }
        var next = change(requirements[index])
        guard next != requirements[index] else { return }
        next.updatedAt = Date()
        let before = requirements[index]
        requirements[index] = next
        markUnsaved(id)
        if before.status != next.status { onStatusChange?(before, next) }
    }

    /// A requirement finished takes the supplements merged into it along.
    func setStatus(_ status: Requirement.Status, of id: UUID, by actor: String = me, reason: String = "") {
        update(id) { requirement in
            guard requirement.status != status else { return requirement }
            var next = requirement
            next.status = status
            next.rejectReason = status == .rejected ? reason : ""
            let why = status == .rejected && !reason.isEmpty ? "：\(reason)" : ""
            return next.noting("状态改为「\(status.title)」\(why)", by: actor)
        }
        guard status == .done, let code = requirement(id)?.code else { return }
        for supplement in supplements(of: id) where supplement.status == .accepted {
            update(supplement.id) { current in
                var next = current
                next.status = .done
                return next.noting("原需求 \(code) 已完成", by: actor)
            }
        }
    }

    /// A supplement stops pointing at a requirement once it is something else.
    func setKind(_ kind: Requirement.Kind, of id: UUID) {
        update(id) { requirement in
            guard requirement.kind != kind else { return requirement }
            var next = requirement
            next.kind = kind
            if kind != .supplement { next.parentID = nil }
            // A supplement is taken on by merging it or handing it to a task, so it waits again.
            if kind == .supplement, next.status == .accepted { next.status = .new }
            return next.noting("类型改为「\(kind.title)」", by: Self.me)
        }
    }

    func setParent(_ parent: UUID, of id: UUID) {
        guard let code = requirement(parent)?.code else { return }
        update(id) { requirement in
            guard requirement.parentID != parent else { return requirement }
            var next = requirement
            next.parentID = parent
            return next.noting("补充给 \(code)", by: Self.me)
        }
    }

    /// A supplement written into the requirement it adds to, before work on that started.
    func mergeSupplement(_ id: UUID) {
        guard let supplement = requirement(id), let parentID = supplement.parentID,
              let parent = requirement(parentID) else { return }
        update(parentID) { $0.mergingSupplement(supplement) }
        update(id) { current in
            var next = current
            next.status = .accepted
            return next.noting("已并入 \(parent.code) 的正文", by: Self.me)
        }
    }

    // MARK: Plans

    /// A session was started on it, for its plan or to look into the bug, or one already
    /// running was joined to it. `event` says which when it is not the plan.
    func recordSession(_ session: RequirementSession, of id: UUID, event: String? = nil) {
        update(id) { requirement in
            guard !requirement.sessions.contains(where: { $0.id == session.id }) else { return requirement }
            var next = requirement
            next.sessions.append(session)
            let what = event ?? (requirement.kind == .bug ? "开始排查" : "开始写技术方案")
            return next.noting("\(what)，在 \((session.directory as NSString).abbreviatingWithTildeInPath)", by: Self.me)
        }
    }

    func decidePlan(_ decision: Requirement.PlanDecision?, of id: UUID) {
        update(id) { requirement in
            guard requirement.planDecision != decision else { return requirement }
            var next = requirement
            next.planDecision = decision
            let text = switch decision {
            case .approved: "方案通过"
            case .skipped: "跳过方案，直接建任务"
            case nil: "方案改回待确认"
            }
            return next.noting(text, by: Self.me)
        }
    }

    /// Writes what a new session is handed into the requirement's folder. Returns the
    /// brief and the folder, which the session is given access to.
    func writeBrief(for id: UUID, directory: String, branch: String?, feedback: String?) throws -> (brief: URL, folder: URL)? {
        try writeBrief(for: id) { requirement, folder in
            AnalysisBrief.render(requirement, folder: folder, directory: directory, branch: branch, feedback: feedback)
        }
    }

    /// The same, for a session that writes the requirement up (`IntakeBrief`).
    func writeIntakeBrief(for id: UUID, origin: IntakeBrief.Origin,
                          documents: [IntakeBrief.Document]) throws -> (brief: URL, folder: URL)? {
        try writeBrief(for: id) { requirement, folder in
            IntakeBrief.render(requirement, folder: folder, origin: origin, documents: documents)
        }
    }

    private func writeBrief(for id: UUID, render: (Requirement, URL) -> String) throws -> (brief: URL, folder: URL)? {
        if stored[id] == nil || unsaved.contains(id) { saveNow() }
        guard let requirement = requirement(id), let folder = folder(of: id) else { return nil }
        return (try archive.writeBrief(render(requirement, folder), in: folder, at: Date()), folder)
    }

    func link(task taskID: UUID, title: String, to id: UUID, made: Bool) {
        update(id) { requirement in
            guard !requirement.taskIDs.contains(taskID) else { return requirement }
            var next = requirement
            next.taskIDs.append(taskID)
            if next.status == .new { next.status = .accepted }
            return next.noting(made ? "转成开发任务「\(title)」" : "关联到开发任务「\(title)」", by: Self.me)
        }
    }

    func unlink(task taskID: UUID, title: String, from id: UUID) {
        update(id) { requirement in
            var next = requirement
            next.taskIDs.removeAll { $0 == taskID }
            return next.noting("取消关联开发任务「\(title)」", by: Self.me)
        }
    }

    /// The task was deleted: every requirement linked to it lets it go, with a line saying so.
    func forget(task taskID: UUID, title: String) {
        for requirement in requirements(linkedTo: taskID) {
            update(requirement.id) { current in
                var next = current
                next.taskIDs.removeAll { $0 == taskID }
                return next.noting("开发任务「\(title)」已删除", by: Self.me)
            }
        }
    }

    func remove(_ id: UUID) {
        requirements.removeAll { $0.id == id }
        unsaved.remove(id)
        guard let previous = stored.removeValue(forKey: id) else { return }
        do {
            try archive.remove(previous)
        } catch {
            log.error("removing \(previous.requirement.code) failed: \(String(describing: error))")
            saveFailure = "没能把 \(previous.requirement.code) 移到废纸篓"
        }
    }

    // MARK: Saving

    private func markUnsaved(_ id: UUID) {
        unsaved.insert(id)
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        var failed: [String] = []
        for id in unsaved {
            guard let requirement = requirement(id) else {
                unsaved.remove(id)
                continue
            }
            do {
                stored[id] = try archive.write(requirement, previous: stored[id])
                unsaved.remove(id)
            } catch {
                log.error("writing \(requirement.code) failed: \(String(describing: error))")
                failed.append(requirement.code)
            }
        }
        saveFailure = failed.isEmpty ? nil : "没能写入 \(failed.joined(separator: "、"))，检查需求文件夹是否可写"
    }

    /// Reads the folders again. Requirements with edits not yet written keep the app's version.
    func reload() {
        let contents = archive.read()
        highestNumber = max(highestNumber, contents.highestNumber)
        var next: [Requirement] = []
        var nextStored: [UUID: StoredRequirement] = [:]
        for item in contents.requirements {
            let id = item.requirement.id
            let previous = stored[id]
            let unchanged = previous.map { $0.hasSameFiles(as: item) } ?? false
            if (unsaved.contains(id) || unchanged), let mine = requirement(id) {
                // Unsaved edits win; and files that are just what the app wrote keep the
                // app's version, which still has the spaces and dates the files round off.
                next.append(mine)
                if let previous { nextStored[id] = previous }
            } else {
                next.append(item.requirement)
                nextStored[id] = item
            }
        }
        // New in the app and not on disk yet.
        for id in unsaved where nextStored[id] == nil {
            if let mine = requirement(id) { next.append(mine) }
        }
        for folder in contents.unreadable {
            log.warning("unreadable requirement folder \(folder.lastPathComponent)")
        }
        next.sort { $0.number < $1.number }
        stored = nextStored
        if next != requirements { requirements = next }
        var nextPlans: [UUID: String] = [:]
        for (id, item) in nextStored {
            if let plan = archive.plan(in: item.folder) { nextPlans[id] = plan }
        }
        if nextPlans != plans { plans = nextPlans }
    }

    /// Withdraws the drafts left unsubmitted too long (`DraftReminder.lifetime`) and returns
    /// them, so their reporters can be told.
    @discardableResult
    func withdrawExpiredDrafts(now: Date = Date()) -> [Requirement] {
        let expired = requirements.filter { DraftReminder.isExpired($0, now: now) }
        for requirement in expired {
            update(requirement.id) { current in
                var next = current
                next.status = .withdrawn
                return next.noting("草稿 7 天没有提交，自动撤回", by: Self.bot, at: now)
            }
        }
        return expired.compactMap { requirement($0.id) }
    }
}
