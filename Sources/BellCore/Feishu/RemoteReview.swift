import BellSupport
import Foundation

/// Code review asked for over a remote channel: which MR a message means, and the cards
/// that answer it. Only the MR link is taken from the message; nothing else in it reaches
/// the review. Cards say which MR and how many findings, never the findings themselves:
/// those stay in the report on this Mac.
public enum RemoteReview {
    /// The MR a message asks to review. Only a full link will do: a bare `!12` or a branch
    /// says nothing about which project, and a chat line easily holds a number.
    public static func request(from text: String) -> Result<ReviewRequest, UserFacingError> {
        let missing = UserFacingError("发一个完整的 GitLab MR 链接，比如 https://gitlab.example.com/group/project/-/merge_requests/12")
        guard text.contains(RemoteCommand.mergeRequestMarker) else { return .failure(missing) }
        do {
            let request = try ReviewRequest.parse(text)
            guard case .mergeRequest(.some, _) = request else { return .failure(missing) }
            return .success(request)
        } catch let failure as UserFacingError {
            return .failure(failure)
        } catch {
            return .failure(missing)
        }
    }

    /// "demo !12": the project's last part and the number; a branch review by repository.
    public static func name(_ request: ReviewRequest, repository: String) -> String {
        switch request {
        case .mergeRequest(let project, let iid):
            "\(project.map { String($0.path.split(separator: "/").last ?? "") } ?? repository) !\(iid)"
        case .branch(let branch):
            "\(repository) \(branch)"
        }
    }

    public static func started(_ request: ReviewRequest) -> FeishuCard {
        FeishuCard(title: "开始审查 \(name(request, repository: ""))", tone: .blue,
                   blocks: [[project(request), "做完会回复在这条消息下面"].compactMap { $0 }.joined(separator: "\n")])
    }

    public static func running(_ request: ReviewRequest) -> FeishuCard {
        FeishuCard(title: "正在审查 \(name(request, repository: ""))", tone: .grey,
                   blocks: ["这个 MR 已经在审查了，做完会回复在发起它的那条消息下面"])
    }

    /// Why a review could not start: no link, no repository, more than one.
    public static func refused(_ reason: String) -> FeishuCard {
        FeishuCard(title: "没法开始审查", tone: .grey, blocks: [RemoteReport.escape(reason)])
    }

    public static func finished(_ record: ReviewRecord, report: String) -> FeishuCard {
        let counts = severityCounts(report)
        let serious = counts.prefix(2).contains { $0 > 0 }
        var blocks = [facts(record), findings(counts)]
        if let link = link(record) { blocks.append(link) }
        return FeishuCard(title: "审查完成 · \(name(record))", tone: serious ? .orange : .green, blocks: blocks,
                          note: "完整报告在 AgentBell 的审查窗口里")
    }

    /// A report already covers the MR's latest commit: nothing ran again.
    public static func alreadyReviewed(_ record: ReviewRecord, report: String) -> FeishuCard {
        let finished = record.finishedAt.formatted(date: .abbreviated, time: .shortened)
        var blocks = ["最新提交 `\(record.head.prefix(7))` 在 \(finished) 审过，没有再跑一次", findings(severityCounts(report))]
        if let link = link(record) { blocks.append(link) }
        return FeishuCard(title: "已经审过 · \(name(record))", tone: .grey, blocks: blocks,
                          note: "完整报告在 AgentBell 的审查窗口里")
    }

    public static func failed(_ request: ReviewRequest, repository: String, message: String) -> FeishuCard {
        var blocks = [RemoteReport.escape(message)]
        if case .mergeRequest(let project?, let iid) = request {
            blocks.append("[打开 MR](https://\(project.host)/\(project.path)/-/merge_requests/\(iid))")
        }
        return FeishuCard(title: "审查没做完 · \(name(request, repository: repository))", tone: .red, blocks: blocks)
    }

    // MARK: Pieces

    private static func name(_ record: ReviewRecord) -> String {
        name(request(of: record), repository: URL(fileURLWithPath: record.repository).lastPathComponent)
    }

    private static func request(of record: ReviewRecord) -> ReviewRequest {
        record.mergeRequest.flatMap { try? ReviewRequest.parse($0) } ?? .branch(record.sourceBranch)
    }

    private static func project(_ request: ReviewRequest) -> String? {
        guard case .mergeRequest(let project?, let iid) = request else { return nil }
        return "项目：\(RemoteReport.escape(project.path)) !\(iid)"
    }

    private static func facts(_ record: ReviewRecord) -> String {
        var lines = [project(request(of: record)) ?? "仓库：\(RemoteReport.escape(URL(fileURLWithPath: record.repository).lastPathComponent))"]
        if let title = record.mergeRequestTitle, !title.isEmpty { lines.append("标题：\(RemoteReport.escape(title))") }
        if let author = record.mergeRequestAuthor, !author.isEmpty { lines.append("作者：\(RemoteReport.escape(author))") }
        lines.append("分支：`\(RemoteReport.escape(record.sourceBranch))` → `\(RemoteReport.escape(record.targetBranch))`")
        lines.append("用时：\(Copy.roundLength(record.finishedAt.timeIntervalSince(record.startedAt)))")
        return lines.joined(separator: "\n")
    }

    /// Findings by severity, P0 first.
    private static func severityCounts(_ report: String) -> [Int] {
        let findings = ReviewFindings.parse(report).findings
        return (0...3).map { level in findings.filter { $0.severity == level }.count }
    }

    private static func findings(_ counts: [Int]) -> String {
        let parts = counts.enumerated().compactMap { level, count in count > 0 ? "P\(level) \(count) 条" : nil }
        return parts.isEmpty ? "发现：没有列出问题" : "发现：" + parts.joined(separator: "　")
    }

    private static func link(_ record: ReviewRecord) -> String? {
        record.mergeRequest.map { "[打开 MR](\($0))" }
    }
}
