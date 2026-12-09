import Foundation

/// A review report hung on a task, and what was done about each comment in it. One per
/// round of review; a later round sees how the earlier ones were handled.
public struct TaskReview: Sendable, Equatable, Identifiable {
    /// Unique within the task, and the start of the file's name.
    public internal(set) var number: Int
    public var id: Int { number }
    public var title: String
    /// The report as received, AgentBell's header included.
    public var report: String
    /// The branch and the commit the report was written against, from AgentBell's
    /// header when it has one.
    public var branch: String?
    public var head: String?
    public var mergeRequest: String?
    /// The repository reviewed, when known; `DevTask.repository(of:)` works it out for
    /// a report hung on before it was kept.
    public var repository: String?
    /// What was done about each comment; empty until filled in after a session.
    public var disposition: String
    /// The Claude sessions started to handle it, oldest first.
    public private(set) var sessionIDs: [String]
    public let createdAt: Date
    public private(set) var handledAt: Date?

    /// A report as received. AgentBell's header gives the branch, commit and MR.
    public init(report: String, repository: String? = nil, createdAt: Date) {
        let header = ReviewHeader(report)
        let text = report.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(number: 0, title: header.map { "评审 \($0.range)" } ?? Self.firstLine(text),
                  report: text, branch: header?.sourceBranch, head: header?.head,
                  mergeRequest: header?.mergeRequest, disposition: "", sessionIDs: [],
                  createdAt: createdAt, handledAt: nil, repository: repository)
    }

    init(number: Int, title: String, report: String, branch: String?, head: String?, mergeRequest: String?,
         disposition: String, sessionIDs: [String], createdAt: Date, handledAt: Date?, repository: String? = nil) {
        self.number = number
        self.repository = repository
        self.title = title
        self.report = report
        self.branch = branch
        self.head = head
        self.mergeRequest = mergeRequest
        self.disposition = disposition
        self.sessionIDs = sessionIDs
        self.createdAt = createdAt
        self.handledAt = handledAt
    }

    public var isHandled: Bool { handledAt != nil }

    public func handled(by sessionID: String) -> TaskReview {
        guard !sessionIDs.contains(sessionID) else { return self }
        var copy = self
        copy.sessionIDs.append(sessionID)
        return copy
    }

    /// The session was taken off the task.
    public func forgetting(session sessionID: String) -> TaskReview {
        var copy = self
        copy.sessionIDs.removeAll { $0 == sessionID }
        return copy
    }

    /// With what was done, once a person confirmed it. Its headings become `###`, so they
    /// cannot be read back as the file's own section.
    public func disposed(_ text: String, at date: Date) -> TaskReview {
        var copy = self
        copy.disposition = TaskIssue.demotingHeadings(text)
        copy.handledAt = date
        return copy
    }

    static func firstLine(_ text: String) -> String {
        let line = text.split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespaces)) } ?? ""
        let title = line.isEmpty ? "评审意见" : line
        return title.count > 60 ? String(title.prefix(59)) + "…" : title
    }
}

/// The lines AgentBell puts at the top of each review report (`ReviewRunner.run`).
public struct ReviewHeader: Sendable, Equatable {
    public let sourceBranch: String
    public let targetBranch: String
    public let head: String?
    public let mergeRequest: String?
    /// Who opened the MR and its title, in reports written since they were added.
    public let mergeRequestAuthor: String?
    public let mergeRequestTitle: String?

    public var range: String { "\(sourceBranch) → \(targetBranch)" }
    public var mergeRequestNumber: Int? { Self.number(ofMergeRequest: mergeRequest) }

    /// 718 for `https://host/group/project/-/merge_requests/718`.
    public static func number(ofMergeRequest url: String?) -> Int? {
        guard let url, let marker = url.range(of: "/-/merge_requests/") else { return nil }
        return Int(url[marker.upperBound...].prefix { $0.isNumber })
    }

    /// Nil when the text does not start with AgentBell's `## Review` header.
    public init?(_ report: String) {
        let lines = report.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let start = lines.firstIndex(where: { !$0.isEmpty }), lines[start] == "## Review" else { return nil }
        var values: [String: String] = [:]
        for line in lines[(start + 1)...] {
            guard line.hasPrefix("- ") else { break }
            let item = line.dropFirst(2)
            for key in ["MR ", "审查范围 ", "源提交 ", "提交人 ", "标题 "] where item.hasPrefix(key) {
                values[key] = item.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
            }
        }
        let range = values["审查范围 "]?.components(separatedBy: " → ")
        guard let range, range.count == 2, !range[0].isEmpty else { return nil }
        sourceBranch = range[0]
        targetBranch = range[1]
        head = values["源提交 "]
        mergeRequest = values["MR "]
        mergeRequestAuthor = values["提交人 "]
        mergeRequestTitle = values["标题 "]
    }

    /// The tasks not closed with a workspace on the report's branch, in `repository` when given.
    public func matchingTasks(_ tasks: [DevTask], repository: String? = nil) -> [DevTask] {
        let root = repository.map { ProjectInfo.lookup(cwd: $0).root }
        return DevTask.listOrder(tasks).filter { task in
            !task.status.isClosed && task.sessions.contains {
                $0.branch == sourceBranch && (root == nil || $0.projectRoot == root)
            }
        }
    }
}

extension TaskIssue {
    /// `#` and `##` lines become `###`.
    static func demotingHeadings(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n")
            .map { $0.hasPrefix("# ") ? "##" + $0 : $0.hasPrefix("## ") ? "#" + $0 : $0 }
            .joined(separator: "\n")
    }
}

// MARK: - The file

/// A review's Markdown in the task's `reviews/` folder:
///
///     ---
///     created: 2026-11-29T08:00:00Z
///     repo: robot-web
///     branch: feat/share
///     head: 3f2a…
///     sessions: [6c1e…]
///     handled: 2026-11-30T09:00:00Z
///     ---
///     # 评审 feat/share → main
///
///     （报告原文）
///
///     ## 处置
///
///     （每条意见怎么处理的）
public enum ReviewDocument {
    static let dispositionHeading = "## 处置"
    private static let knownKeys: Set<String> = ["created", "repo", "branch", "head", "mr", "sessions", "handled"]

    public static func render(_ review: TaskReview) -> String {
        var properties = ["created: \(IssueDocument.dateString(review.createdAt))"]
        if let repository = review.repository { properties.append("repo: \(IssueDocument.quoted(repository))") }
        if let branch = review.branch { properties.append("branch: \(branch)") }
        if let head = review.head { properties.append("head: \(head)") }
        if let mr = review.mergeRequest { properties.append("mr: \(mr)") }
        if !review.sessionIDs.isEmpty { properties.append("sessions: [\(review.sessionIDs.joined(separator: ", "))]") }
        if let handled = review.handledAt { properties.append("handled: \(IssueDocument.dateString(handled))") }
        var blocks = ["---\n" + properties.joined(separator: "\n") + "\n---",
                      "# " + review.title.replacingOccurrences(of: "\n", with: " ")]
        if !review.report.isEmpty { blocks.append(review.report) }
        // Always written, even empty: a `## 处置` line inside the report is then never the last.
        blocks.append(dispositionHeading)
        if !review.disposition.isEmpty { blocks.append(review.disposition) }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// The report may hold `## ` headings of its own (AgentBell's starts with one), so the
    /// disposition is only what follows the last `## 处置`.
    static func parse(_ text: String, number: Int) -> TaskReview {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var properties: [String: String] = [:]
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            for line in lines[1..<end] {
                if let (key, value) = IssueDocument.property(line), knownKeys.contains(key) { properties[key] = value }
            }
            lines.removeSubrange(0...end)
        }
        var title = ""
        if let index = lines.firstIndex(where: { $0.hasPrefix("# ") }) {
            title = String(lines[index].dropFirst(2)).trimmingCharacters(in: .whitespaces)
            lines.remove(at: index)
        }
        var disposition = ""
        if let start = lines.lastIndex(where: { $0.trimmingCharacters(in: .whitespaces) == dispositionHeading }) {
            disposition = lines[(start + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            lines.removeSubrange(start...)
        }
        return TaskReview(
            number: number, title: title,
            report: lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
            branch: properties["branch"], head: properties["head"], mergeRequest: properties["mr"],
            disposition: disposition, sessionIDs: properties["sessions"].map(IssueDocument.list) ?? [],
            createdAt: properties["created"].flatMap(IssueDocument.date) ?? Date(timeIntervalSince1970: 0),
            handledAt: properties["handled"].flatMap(IssueDocument.date),
            repository: properties["repo"].flatMap { $0.isEmpty ? nil : $0 }
        )
    }
}

// MARK: - In the task

extension DevTask {
    public var nextReviewNumber: Int { (reviews.map(\.number).max() ?? 0) + 1 }

    /// Numbered after the others. A task paused, done or cancelled with a new report to
    /// handle is in progress again.
    public func addingReview(_ review: TaskReview) -> DevTask {
        var added = review
        added.number = nextReviewNumber
        var copy = self
        copy.reviews.append(added)
        if !copy.status.isActive { copy.status = .inProgress }
        return copy
    }

    public func updatingReview(_ number: Int, _ change: (TaskReview) -> TaskReview) -> DevTask {
        guard let index = reviews.firstIndex(where: { $0.number == number }) else { return self }
        var copy = self
        var changed = change(reviews[index])
        changed.number = number
        copy.reviews[index] = changed
        return copy
    }

    public func removingReview(_ number: Int) -> DevTask {
        var copy = self
        copy.reviews.removeAll { $0.number == number }
        return copy
    }
}

/// Reviews live in the task's `reviews/` folder as `01 评审 feat-share → main.md`; the
/// number in front is the identity.
extension TaskArchive {
    static let reviewsFolderName = "reviews"

    func readReviews(in folder: URL) -> (reviews: [TaskReview], files: [String: String]) {
        let directory = folder.appendingPathComponent(Self.reviewsFolderName, isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var reviews: [TaskReview] = []
        var files: [String: String] = [:]
        var numbers: Set<Int> = []
        for name in names.sorted() where name.hasSuffix(".md") {
            guard let number = Self.issueNumber(name), numbers.insert(number).inserted,
                  let text = try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
            else { continue }
            reviews.append(ReviewDocument.parse(text, number: number))
            files[name] = text
        }
        return (reviews.sorted { $0.number < $1.number }, files)
    }

    /// Writes what changed; a review no longer on the task is discarded. Files keep the
    /// name they got: a report's title rarely changes, and a rename would lose hand edits
    /// to the name.
    func writeReviews(_ reviews: [TaskReview], in folder: URL, previous: StoredTask?) throws -> [String: String] {
        let directory = folder.appendingPathComponent(Self.reviewsFolderName, isDirectory: true)
        let previousFiles = previous?.reviewFiles ?? [:]
        var previousNames: [Int: String] = [:]
        for name in previousFiles.keys.sorted() {
            if let number = Self.issueNumber(name), previousNames[number] == nil { previousNames[number] = name }
        }
        if !reviews.isEmpty {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        var files: [String: String] = [:]
        for review in reviews {
            let text = ReviewDocument.render(review)
            let name = try previousNames[review.number] ?? freeReviewName(review, in: directory)
            let url = directory.appendingPathComponent(name)
            if previousFiles[name] != text || !FileManager.default.fileExists(atPath: url.path) {
                try Data(text.utf8).write(to: url, options: .atomic)
            }
            files[name] = text
        }
        let kept = Set(reviews.map(\.number))
        for (number, name) in previousNames where !kept.contains(number) {
            try discard(directory.appendingPathComponent(name))
        }
        return files
    }

    private func freeReviewName(_ review: TaskReview, in directory: URL) throws -> String {
        let base = "\(Self.paddedNumber(review.number)) \(Self.safeName(review.title, empty: "评审意见"))"
        for name in Self.candidates(base, ext: ".md")
        where !FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) {
            return name
        }
        throw TaskArchiveError.noFreeName(base)
    }
}

// MARK: - Handing it to a session

/// What a new session is handed to work through a review: the report, the commit it was
/// written against, the task's summary, and how earlier rounds were handled.
public enum ReviewBrief {
    /// The heading the session's last reply puts the outcome under.
    static let outcomeHeading = "## 处置结果"

    public static func render(task: DevTask, review: TaskReview, taskFolder: URL,
                              directory: String, branch: String?) -> String {
        var lines = ["# 处理评审意见：\(task.title)", ""]
        lines.append("这份说明是自动生成的。任务的记录在 `\(taskFolder.path)`，可以直接读。")
        lines += ["", "## 任务", ""]
        lines.append("- 工作目录：`\(directory)`" + (branch.map { "，分支 `\($0)`" } ?? ""))
        if let head = review.head {
            lines.append("- 评审基于提交 `\(head)`。之后又有提交时，先看 `git log \(head)..HEAD`，已经改过的意见不用重复改。")
        }
        if let mr = review.mergeRequest { lines.append("- MR：\(mr)") }
        if !task.nextStep.isEmpty { lines.append("- 下一步：\(task.nextStep)") }
        let summary = task.repository(of: review).map { task.delivery($0).summary } ?? task.combinedSummary
        lines += ["", "## 之前的决策", ""]
        lines.append(summary.isEmpty
                     ? "这个任务还没有小结。需要背景时读代码和提交记录。"
                     : TaskIssue.demotingHeadings(summary))
        let earlier = task.reviews.filter { $0.number < review.number && !$0.disposition.isEmpty }
        if !earlier.isEmpty {
            lines += ["", "## 之前几轮的处置", "", "重复提出的意见，之前说明过不改的，沿用当时的理由。", ""]
            for round in earlier {
                lines += ["### \(round.title)", "", round.disposition, ""]
            }
        }
        lines += ["", "## 评审报告", "", TaskIssue.demotingHeadings(review.report), ""]
        lines += [
            "## 怎么做",
            "",
            "1. 先逐条列出处置：改、不改（写理由）、待确认。等我确认后再动手。",
            "2. 改完后跑相关的测试。",
            "3. 不要修改任务文件夹里的文件，处置结果会自动回填。",
            "4. 全部处理完后，最后一条回复以 `\(outcomeHeading)` 开头，逐条写：意见、处置（已改／不改／待确认）、改了哪里或不改的理由。",
            "",
        ]
        return lines.joined(separator: "\n")
    }

    /// The part of the session's reply from `## 处置结果` on, or the whole reply.
    public static func outcome(in reply: String) -> String {
        let lines = reply.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(outcomeHeading) })
        else { return reply.trimmingCharacters(in: .whitespacesAndNewlines) }
        return lines[(start + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension TaskArchive {
    /// Saves a review brief in the task's `briefs/` folder, named by when it was made.
    public func writeReviewBrief(_ text: String, number: Int, in folder: URL, at date: Date) throws -> URL {
        let directory = folder.appendingPathComponent(IssueBrief.briefsFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = "\(formatter.string(from: date)) 处理评审 \(Self.paddedNumber(number))"
        for name in Self.candidates(base, ext: ".md") {
            let url = directory.appendingPathComponent(name)
            do {
                try Data(text.utf8).write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw TaskArchiveError.noFreeName(base)
    }
}
