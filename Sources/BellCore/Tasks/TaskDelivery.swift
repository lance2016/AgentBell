import Foundation

/// What a task delivers from one repository: the summary of the work done there and the
/// MR it went into. A task over a backend and a frontend has one for each; most have one.
public struct TaskDelivery: Sendable, Equatable {
    /// The repository's name, as `TaskWorkspace.projectName` gives it.
    public let repository: String
    /// What was changed, why, and what was left out, as written by Claude and edited
    /// since; empty until one is made.
    public var summary: String
    /// The session that wrote the summary.
    public var summaryRun: SummaryRun?
    /// The merge request submitted from the repository. Nil until one is.
    public var mergeRequest: TaskMergeRequest?

    public init(repository: String, summary: String = "", summaryRun: SummaryRun? = nil,
                mergeRequest: TaskMergeRequest? = nil) {
        self.repository = repository
        self.summary = summary
        self.summaryRun = summaryRun
        self.mergeRequest = mergeRequest
    }

    var isEmpty: Bool { summary.isEmpty && summaryRun == nil && mergeRequest == nil }
}

extension DevTask {
    /// The repositories the task spans, in the order first linked, then any only a
    /// delivery still names.
    public var repositories: [String] {
        var names: [String] = []
        for name in sessions.map(\.projectName) + deliveries.map(\.repository) where !names.contains(name) {
            names.append(name)
        }
        return names
    }

    /// Work in more than one repository: summaries, MRs, issues and memos are told apart.
    public var spansRepositories: Bool { repositories.count > 1 }

    /// The repository linked most recently, where work is delivered from when only one is
    /// meant. Nil for a task with nothing linked.
    public var latestRepository: String? {
        TaskWorkspace.latestRepository(in: sessions) ?? deliveries.first?.repository
    }

    /// The repository's delivery, empty when nothing was written for it yet.
    public func delivery(_ repository: String) -> TaskDelivery {
        deliveries.first { $0.repository == repository } ?? TaskDelivery(repository: repository)
    }

    /// Changes one repository's delivery; one left with nothing in it is dropped.
    public func updatingDelivery(_ repository: String, _ change: (TaskDelivery) -> TaskDelivery) -> DevTask {
        var copy = self
        let changed = change(delivery(repository))
        if let index = deliveries.firstIndex(where: { $0.repository == repository }) {
            if changed.isEmpty { copy.deliveries.remove(at: index) } else { copy.deliveries[index] = changed }
        } else if !changed.isEmpty {
            copy.deliveries.append(changed)
        }
        return copy
    }

    /// A summary or MR kept before the task had any repository, from a task whose sessions
    /// were all taken off, goes to the first repository linked after, unless it has one.
    func namingUnnamedDelivery(_ repository: String) -> DevTask {
        guard !repository.isEmpty, let index = deliveries.firstIndex(where: { $0.repository.isEmpty }),
              !deliveries.contains(where: { $0.repository == repository }) else { return self }
        var copy = self
        let unnamed = deliveries[index]
        copy.deliveries[index] = TaskDelivery(repository: repository, summary: unnamed.summary,
                                              summaryRun: unnamed.summaryRun, mergeRequest: unnamed.mergeRequest)
        return copy
    }

    /// Every MR submitted from the task, in the order of the deliveries.
    public var mergeRequests: [TaskMergeRequest] { deliveries.compactMap(\.mergeRequest) }

    /// Every summary as one text, for what reads the task as a whole: alone as written,
    /// or each under its repository's name when there are several.
    public var combinedSummary: String {
        TaskSummary.renderFile(self)
    }

    /// The directories linked in the repository, each once.
    public func workspaces(in repository: String) -> [TaskWorkspace] {
        workspaces.filter { $0.projectName == repository }
    }

    /// The repository's directories, the one linked most recently first.
    public func recentDirectories(in repository: String) -> [String] {
        let inside = Set(sessions.filter { $0.projectName == repository }.map(\.workDirectory))
        return recentDirectories.filter(inside.contains)
    }

    /// The issues about the repository and those about the whole task.
    public func issues(for repository: String) -> [TaskIssue] {
        issues.filter { $0.repository == nil || $0.repository == repository }
    }

    /// The repository a review is about: the one it was hung on, else the one whose MR it
    /// reviewed, else the only one with a workspace on its branch, else the one linked
    /// last. Nil only for a task with no repository.
    public func repository(of review: TaskReview) -> String? {
        let names = repositories
        if let named = review.repository, names.contains(named) { return named }
        if let link = review.mergeRequest,
           let delivery = deliveries.first(where: { $0.mergeRequest?.url == link }) {
            return delivery.repository
        }
        if let branch = review.branch {
            let matching = Set(sessions.filter { $0.branch == branch }.map(\.projectName))
            if matching.count == 1 { return matching.first }
        }
        return latestRepository
    }

    /// The reviews about the repository; for a task with no repository, `""` has them all.
    public func reviews(in repository: String) -> [TaskReview] {
        reviews.filter { (self.repository(of: $0) ?? "") == repository }
    }
}

// MARK: - MRs that go together

extension DevTask {
    /// The task's MRs in other repositories, still open or merged, to link from this one's.
    public func companionMergeRequests(of repository: String) -> [(repository: String, request: TaskMergeRequest)] {
        deliveries.compactMap { delivery in
            guard delivery.repository != repository, let request = delivery.mergeRequest,
                  request.state != .closed else { return nil }
            return (delivery.repository, request)
        }
    }

    /// The repository's summary, then links to the MRs of the task's other repositories,
    /// so a reviewer finds them and they are merged together.
    public func mergeRequestDescription(for repository: String) -> String {
        let summary = delivery(repository).summary
        let companions = companionMergeRequests(of: repository)
        guard !companions.isEmpty else { return summary }
        let lines = companions.map { item in
            "- \(item.repository)：" + (item.request.number.map { "!\($0) " } ?? "") + item.request.url
        }
        return summary + "\n\n---\n\n配套 MR（需要一起合并）：\n\n" + lines.joined(separator: "\n")
    }

    /// MRs of other repositories made after the repository's own was sent: its
    /// description does not link to them yet.
    public func unlinkedCompanions(of repository: String) -> [String] {
        guard let own = delivery(repository).mergeRequest, own.state != .merged, own.state != .closed else { return [] }
        let linked = Set(own.companions ?? [])
        return companionMergeRequests(of: repository).map(\.request.url).filter { !linked.contains($0) }
    }
}

extension TaskWorkspace {
    /// The repository of the directory linked most recently.
    static func latestRepository(in sessions: [TaskWorkspace]) -> String? {
        var latest: (at: Date, index: Int, name: String)?
        for (index, session) in sessions.enumerated() {
            if let current = latest, (session.linkedAt, index) < (current.at, current.index) { continue }
            latest = (session.linkedAt, index, session.projectName)
        }
        return latest?.name
    }
}

/// A Markdown file kept for several repositories at once: what is about the whole task
/// first, then a `# 仓库名` heading for each repository. Only the names of the task's
/// repositories count as headings, and none inside a code fence, so a `# ` line written
/// in the text, such as a shell comment, stays text.
enum RepositorySections {
    struct Section: Equatable {
        let repository: String
        let text: String
    }

    /// The text before the first heading, and each repository's text in the order written.
    static func split(_ text: String, repositories: Set<String>) -> (common: String, sections: [Section]) {
        var common: [String] = []
        var sections: [(repository: String, lines: [String])] = []
        var inFence = false
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inFence.toggle() }
            if !inFence, line.hasPrefix("# "),
               case let name = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces),
               repositories.contains(name) {
                sections.append((name, []))
            } else if sections.isEmpty {
                common.append(line)
            } else {
                sections[sections.count - 1].lines.append(line)
            }
        }
        return (trimmed(common), sections.map { Section(repository: $0.repository, text: trimmed($0.lines)) })
    }

    /// The common text, then each section under its heading, empty ones left out.
    static func join(common: String, sections: [Section]) -> String {
        let blocks = [common].filter { !isBlank($0) }
            + sections.filter { !isBlank($0.text) }.map { "# \($0.repository)\n\n\($0.text)" }
        return blocks.joined(separator: "\n\n")
    }

    /// Blank lines around the text go; spaces starting or ending a line stay, as they may
    /// matter in a command.
    private static func trimmed(_ lines: [String]) -> String {
        lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
