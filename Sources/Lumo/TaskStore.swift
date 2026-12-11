import BellCore
import BellSupport
import Foundation
import Observation

enum TaskPreference {
    /// Where task folders are kept; empty for `TaskArchive.defaultRoot`.
    static let folder = "tasks.folder"

    static var root: URL {
        let path = UserDefaults.standard.string(forKey: folder) ?? ""
        return path.isEmpty ? TaskArchive.defaultRoot : URL(fileURLWithPath: path, isDirectory: true)
    }
}

/// The development tasks, one folder each (see `TaskArchive`). Edits land at once; writes
/// wait a moment so typing in a field saves once, and quitting writes what is left.
/// Changes made to the folders outside the app, in Finder or an editor, are read back.
@MainActor
@Observable
final class TaskStore {
    private(set) var tasks: [DevTask] = []
    private(set) var attachmentFailures: [UUID: String] = [:]
    /// Why the last write to the task folders failed, shown on the tasks page with 重试;
    /// nil once everything is written.
    private(set) var saveFailure: String?

    @ObservationIgnored private var archive: TaskArchive
    /// Each task as last read or written, by id.
    @ObservationIgnored private var stored: [UUID: StoredTask] = [:]
    /// Tasks changed in the app and not yet written.
    @ObservationIgnored private var unsaved: Set<UUID> = []
    /// Folders of deleted tasks that could not be moved to the Trash, tried again on 重试.
    @ObservationIgnored private var unremoved: [UUID: StoredTask] = [:]
    @ObservationIgnored private var reportedUnreadable: Set<URL> = []
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private let log = AppLog("tasks")
    /// A task was deleted in the app, as it was just before.
    @ObservationIgnored var onRemove: ((DevTask) -> Void)?
    private static let saveDelay: Duration = .milliseconds(500)

    var root: URL { archive.root }

    init(root: URL = TaskPreference.root) {
        archive = TaskArchive(root: root)
    }

    /// Moves 1.x's `tasks.json` into folders first, once.
    func load() {
        do {
            if let count = try archive.migrate(legacy: TaskArchive.legacyFile) {
                log.info("moved \(count) tasks from tasks.json into folders")
            }
        } catch {
            log.error("moving tasks.json into folders failed: \(String(describing: error))")
        }
        reload()
        watch()
    }

    func task(_ id: UUID) -> DevTask? {
        tasks.first { $0.id == id }
    }

    func tasks(containing sessionID: String) -> [DevTask] {
        tasks.filter { $0.contains(sessionID: sessionID) }
    }

    func folder(of id: UUID) -> URL? {
        stored[id]?.folder
    }

    /// Nil when the title is blank.
    @discardableResult
    func add(title: String) -> DevTask? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let task = DevTask(title: title, createdAt: Date())
        tasks.append(task)
        markUnsaved(task.id)
        return task
    }

    /// Named after the session, already in progress, with its workspace linked.
    func add(from session: Session) -> DevTask {
        let now = Date()
        let task = DevTask(title: session.title, status: .inProgress, createdAt: now)
            .linking(TaskWorkspace(session: session, at: now))
        tasks.append(task)
        markUnsaved(task.id)
        return task
    }

    func link(_ session: Session, to id: UUID) {
        update(id) { $0.linking(TaskWorkspace(session: session, at: Date())) }
    }

    func unlink(session sessionID: String, from id: UUID) {
        update(id) { $0.unlinking(sessionID: sessionID) }
    }

    /// 指定工作目录: the folder the workspace's work is in, or nil to follow its session.
    func pin(_ folder: String?, for workspace: TaskWorkspace, in id: UUID) {
        update(id) { $0.pinning(folder, for: workspace) }
    }

    func unlink(workspace cwd: String, from id: UUID) {
        update(id) { $0.unlinking(workspace: cwd) }
    }

    func update(_ id: UUID, _ change: (DevTask) -> DevTask) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        var next = change(tasks[index])
        guard next != tasks[index] else { return }
        next.updatedAt = Date()
        next.lastChange = DevTask.changeSummary(from: tasks[index], to: next)
        tasks[index] = next
        markUnsaved(id)
    }

    /// Moves each linked session's workspace to the worktree it now works in
    /// (`DevTask.following`). Not an edit: the task keeps its update time and last change.
    func follow(_ sessions: some Collection<Session>) {
        for index in tasks.indices {
            let next = sessions.reduce(tasks[index]) { $0.following($1) }
            guard next != tasks[index] else { continue }
            tasks[index] = next
            markUnsaved(next.id)
        }
    }

    /// What GitLab said about a repository's MR. Not an edit: the task keeps its update
    /// time and last change. Dropped when the repository has moved on to another MR meanwhile.
    func recordMergeRequestState(_ mergeRequest: TaskMergeRequest, of key: DeliveryKey) {
        guard let index = tasks.firstIndex(where: { $0.id == key.task }) else { return }
        let current = tasks[index].delivery(key.repository).mergeRequest
        guard current?.url == mergeRequest.url, current != mergeRequest else { return }
        tasks[index] = tasks[index].updatingDelivery(key.repository) { delivery in
            var next = delivery
            next.mergeRequest = mergeRequest
            return next
        }
        markUnsaved(key.task)
    }

    // MARK: - Issues

    /// Records the issue on the task and copies its attachments in. Returns its number.
    @discardableResult
    func addIssue(_ issue: TaskIssue, attachments: [IssueAttachment] = [], to id: UUID) -> Int? {
        guard let number = task(id)?.nextIssueNumber else { return nil }
        update(id) { $0.addingIssue(issue) }
        attach(attachments, toIssue: number, of: id)
        return number
    }

    /// A task of its own for an issue that belongs to none, named after it. Made from a
    /// project, it holds that project's directory, ready for a session.
    func addTask(for issue: TaskIssue, attachments: [IssueAttachment] = [], project: String?) -> DevTask {
        let now = Date()
        var task = DevTask(title: issue.title, status: .inProgress, createdAt: now)
        if let project {
            task = task.linking(TaskWorkspace(directory: project, project: ProjectInfo.lookup(cwd: project), at: now))
        }
        tasks.append(task)
        markUnsaved(task.id)
        addIssue(issue, attachments: attachments, to: task.id)
        return self.task(task.id) ?? task
    }

    func updateIssue(_ number: Int, of id: UUID, _ change: (TaskIssue) -> TaskIssue) {
        update(id) { $0.updatingIssue(number, change) }
    }

    /// The issue's file and attachments go to the Trash on the next save.
    func removeIssue(_ number: Int, of id: UUID) {
        update(id) { $0.removingIssue(number) }
    }

    /// Copied beside the issue's Markdown at once; the task is written first when new.
    func attach(_ attachments: [IssueAttachment], toIssue number: Int, of id: UUID) {
        guard !attachments.isEmpty, task(id)?.issues.contains(where: { $0.number == number }) == true else { return }
        if stored[id] == nil { saveNow() }
        guard let folder = stored[id]?.folder else {
            attachmentFailures[id] = "无法写入任务目录，附件未添加。"
            return
        }
        var names: [String] = []
        var failed: [String] = []
        for attachment in attachments {
            do {
                switch attachment {
                case .file(let url):
                    names.append(try archive.attach(file: url, toIssue: number, in: folder))
                case .image(let data, let name):
                    names.append(try archive.attach(data: data, named: name, toIssue: number, in: folder))
                }
            } catch {
                failed.append(attachment.name)
                log.error("attaching a file failed: \(String(describing: error))")
            }
        }
        updateIssue(number, of: id) { issue in
            var next = issue
            next.attachments += names
            return next
        }
        attachmentFailures[id] = failed.isEmpty ? nil : "无法添加附件：\(failed.joined(separator: "、"))"
    }

    func dismissAttachmentFailure(of id: UUID) {
        attachmentFailures[id] = nil
    }

    func removeAttachment(_ name: String, fromIssue number: Int, of id: UUID) {
        if let folder = stored[id]?.folder {
            do {
                try archive.discardAttachment(name, in: folder)
            } catch {
                log.error("moving an attachment to the Trash failed: \(String(describing: error))")
            }
        }
        updateIssue(number, of: id) { issue in
            var next = issue
            next.attachments.removeAll { $0 == name }
            return next
        }
    }

    func attachmentURL(_ name: String, of id: UUID) -> URL? {
        stored[id].map { TaskArchive.issuesFolder(in: $0.folder).appendingPathComponent(name) }
    }

    // MARK: - Sessions for issues

    /// Writes what a new session is handed for these issues into the task's folder.
    /// Returns the brief and the task folder, which the session is given access to.
    func writeBrief(for id: UUID, issues numbers: [Int], directory: String,
                    branch: String?) throws -> (brief: URL, folder: URL)? {
        if stored[id] == nil || unsaved.contains(id) { saveNow() }
        guard let task = task(id), let folder = stored[id]?.folder else { return nil }
        let issues = task.issues.filter { numbers.contains($0.number) }
        let text = IssueBrief.render(task: task, issues: issues, taskFolder: folder,
                                     directory: directory, branch: branch)
        return (try archive.writeBrief(text, numbers: numbers, in: folder, at: Date()), folder)
    }

    /// The session started for the issues: on the task as a workspace, on each issue as
    /// the session that handles it.
    func recordStart(of sessionID: String, in directory: String, for numbers: [Int], of id: UUID) {
        let workspace = TaskWorkspace(sessionID: sessionID, directory: directory,
                                      project: ProjectInfo.lookup(cwd: directory), at: Date())
        update(id) { task in
            numbers.reduce(task.linking(workspace)) { task, number in
                task.updatingIssue(number) { $0.handled(by: sessionID) }
            }
        }
    }

    /// The last reply of the latest session that handled the issue, or nil when it has
    /// not answered yet or its transcript is gone.
    func lastReply(forIssue number: Int, of id: UUID) -> String? {
        guard let task = task(id),
              let sessionID = task.issues.first(where: { $0.number == number })?.sessionIDs.last,
              let cwd = task.sessions.first(where: { $0.sessionID == sessionID })?.cwd,
              let url = Transcript.locate(sessionID: sessionID, cwd: cwd) else { return nil }
        let reply = Transcript.conversation(url).last { !$0.reply.isEmpty }?.reply
        return reply.map { IssueBrief.outcome(for: number, in: $0) }
    }

    func resolveIssue(_ number: Int, of id: UUID, with resolution: String) {
        updateIssue(number, of: id) { $0.resolved(with: resolution, at: Date()) }
    }

    // MARK: - Reviews

    /// Hangs the report on the task as a new round. Returns its number.
    @discardableResult
    func addReview(_ review: TaskReview, to id: UUID) -> Int? {
        guard let number = task(id)?.nextReviewNumber else { return nil }
        update(id) { $0.addingReview(review) }
        return number
    }

    /// A task of its own for a report that belongs to none, named after it, with the
    /// repository's directory when known.
    func addTask(forReview review: TaskReview, project: String?) -> DevTask {
        let now = Date()
        var task = DevTask(title: review.branch ?? review.title, status: .inProgress, createdAt: now)
        if let project {
            task = task.linking(TaskWorkspace(directory: project, project: ProjectInfo.lookup(cwd: project), at: now))
        }
        tasks.append(task)
        markUnsaved(task.id)
        addReview(review, to: task.id)
        return self.task(task.id) ?? task
    }

    func updateReview(_ number: Int, of id: UUID, _ change: (TaskReview) -> TaskReview) {
        update(id) { $0.updatingReview(number, change) }
    }

    func removeReview(_ number: Int, of id: UUID) {
        update(id) { $0.removingReview(number) }
    }

    /// Writes what a new session is handed for the review into the task's folder.
    func writeReviewBrief(for id: UUID, review number: Int, directory: String,
                          branch: String?) throws -> (brief: URL, folder: URL)? {
        if stored[id] == nil || unsaved.contains(id) { saveNow() }
        guard let task = task(id), let folder = stored[id]?.folder,
              let review = task.reviews.first(where: { $0.number == number }) else { return nil }
        let text = ReviewBrief.render(task: task, review: review, taskFolder: folder, directory: directory, branch: branch)
        return (try archive.writeReviewBrief(text, number: number, in: folder, at: Date()), folder)
    }

    func recordReviewStart(of sessionID: String, in directory: String, for number: Int, of id: UUID) {
        let workspace = TaskWorkspace(sessionID: sessionID, directory: directory,
                                      project: ProjectInfo.lookup(cwd: directory), at: Date())
        update(id) { $0.linking(workspace).updatingReview(number) { $0.handled(by: sessionID) } }
    }

    /// The outcome in the last reply of the latest session that handled the review, or
    /// nil when it has not answered yet or its transcript is gone.
    func lastReply(forReview number: Int, of id: UUID) -> String? {
        guard let task = task(id),
              let sessionID = task.reviews.first(where: { $0.number == number })?.sessionIDs.last,
              let cwd = task.sessions.first(where: { $0.sessionID == sessionID })?.cwd,
              let url = Transcript.locate(sessionID: sessionID, cwd: cwd) else { return nil }
        let reply = Transcript.conversation(url).last { !$0.reply.isEmpty }?.reply
        return reply.map(ReviewBrief.outcome)
    }

    func dispose(_ number: Int, of id: UUID, with text: String) {
        updateReview(number, of: id) { $0.disposed(text, at: Date()) }
    }

    // MARK: - Removing

    /// The folder goes to the Trash.
    func remove(_ id: UUID) {
        if let removed = task(id) { onRemove?(removed) }
        tasks.removeAll { $0.id == id }
        unsaved.remove(id)
        guard let previous = stored.removeValue(forKey: id) else { return }
        unremoved[id] = previous
        removeFolders()
    }

    /// Writes again what failed to be written, and trashes the folders not trashed.
    func retrySave() {
        removeFolders()
        saveNow()
    }

    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        var failure: String?
        for id in unsaved {
            guard let task = task(id) else {
                unsaved.remove(id)
                continue
            }
            do {
                stored[id] = try archive.save(task, over: stored[id])
                unsaved.remove(id)
            } catch {
                log.error("saving a task failed: \(String(describing: error))")
                failure = "改动没能写进任务文件夹（\(error.localizedDescription)），现在只在内存里，退出会丢。"
            }
        }
        report(failure)
    }

    private func removeFolders() {
        var failure: String?
        for (id, previous) in unremoved {
            do {
                try archive.remove(previous)
                unremoved[id] = nil
            } catch {
                log.error("moving a task folder to the Trash failed: \(String(describing: error))")
                failure = "删除的任务文件夹没能移到废纸篓（\(error.localizedDescription)），下次打开可能又出现。"
            }
        }
        report(failure)
    }

    /// The failure of the write just tried; cleared once nothing is left unwritten.
    private func report(_ failure: String?) {
        if let failure {
            saveFailure = failure
        } else if unsaved.isEmpty && unremoved.isEmpty {
            saveFailure = nil
        }
    }

    /// Moves every task folder to `folder` and keeps tasks there from now on. On failure
    /// the tasks stay where they were, except any already moved.
    func relocate(to folder: URL) throws {
        saveNow()
        try archive.moveAll(to: folder)
        archive = TaskArchive(root: folder)
        stored = [:]
        reload()
        watch()
    }

    // MARK: - Reading back

    /// Takes what is on disk, except tasks with edits not yet written and tasks whose
    /// files hold just what the app last wrote: reading those back could undo typing
    /// (the Markdown is read leniently, so text does not always come back byte for byte).
    private func reload() {
        let contents = archive.load()
        for folder in contents.unreadable where reportedUnreadable.insert(folder).inserted {
            log.warning("a task folder from \(folder.lastPathComponent.prefix(10)) cannot be read and is left as it is")
        }

        var next: [DevTask] = []
        var nextStored: [UUID: StoredTask] = [:]
        for entry in contents.tasks where nextStored[entry.task.id] == nil {
            let id = entry.task.id
            let current = task(id)
            let unchanged = stored[id].map(entry.hasSameFiles) ?? false
            if let current, unsaved.contains(id) || unchanged {
                next.append(current)
            } else {
                next.append(entry.task)
            }
            nextStored[id] = entry
        }
        // New, or deleted outside the app while being edited: written again on save.
        next += tasks.filter { nextStored[$0.id] == nil && unsaved.contains($0.id) }

        stored = nextStored
        next.sort { $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt }
        if next != tasks { tasks = next }
    }

    private func watch() {
        watcher?.stop()
        try? FileManager.default.createDirectory(at: archive.root, withIntermediateDirectories: true)
        watcher = FolderWatcher(folder: archive.root) { [weak self] in self?.reload() }
    }

    private func markUnsaved(_ id: UUID) {
        unsaved.insert(id)
        guard pendingSave == nil else { return }
        pendingSave = Task {
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            pendingSave = nil
            saveNow()
        }
    }
}

/// A file to put beside an issue: one picked or dropped, or a pasted image.
enum IssueAttachment: Equatable {
    case file(URL)
    case image(Data, name: String)

    var name: String {
        switch self {
        case .file(let url): url.lastPathComponent
        case .image(_, let name): name
        }
    }
}
