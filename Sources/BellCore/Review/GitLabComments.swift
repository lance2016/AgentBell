import BellSupport
import Foundation
import PeerWire

/// One comment a report could become on its MR. Nothing is posted unless the user
/// ticks it.
public struct CommentCandidate: Sendable, Equatable, Identifiable {
    /// `P2-1`, or `summary` for the conclusion.
    public let id: String
    public let severity: Int?
    public let title: String
    /// What is posted.
    public let note: String
    /// A line comment's place in the diff; nil for a thread on the MR.
    public let position: DiffPosition?
    /// Why it cannot sit on a line, when it has a location.
    public let fallback: String?

    public static let summaryID = "summary"
}

/// What GitLab says about an MR, for commenting on it.
public struct CommentTarget: Sendable, Equatable {
    public let project: ReviewProject
    public let iid: Int
    public let baseSHA: String
    public let startSHA: String
    public let headSHA: String
    public let files: [DiffFile]
    /// Drafts of the user's already on it: publishing would send them too.
    public let pendingDrafts: Int
}

/// 发到 GitLab: a report's findings as comments on its MR, as drafts first and then
/// published at once, so the author gets one notice.
public enum GitLabComments {
    /// The conclusion first, then each finding, all unticked.
    public static func candidates(report: String, reviewedHead: String, target: CommentTarget?) -> [CommentCandidate] {
        let (summary, findings) = ReviewFindings.parse(report)
        let current = target.map { $0.headSHA == reviewedHead } ?? false
        var candidates: [CommentCandidate] = []
        if let summary {
            candidates.append(CommentCandidate(id: CommentCandidate.summaryID, severity: nil, title: "审查结论",
                                               note: "**审查结论**\n\n" + summary, position: nil, fallback: nil))
        }
        for finding in findings {
            let position = current ? target.flatMap { DiffAnchor.position(for: finding.locations, in: $0.files) } : nil
            let fallback: String? = if finding.locations.isEmpty || position != nil {
                nil
            } else if target == nil {
                nil
            } else if !current {
                "审查之后 MR 又有新提交，行号可能对不上，作为讨论发出"
            } else {
                "位置不在这次改动里，作为讨论发出"
            }
            candidates.append(CommentCandidate(
                id: finding.id, severity: finding.severity, title: finding.title,
                note: "**\(finding.id) \(finding.title)**\n\n\(finding.body)", position: position, fallback: fallback))
        }
        return candidates
    }

    /// The MR's commits, changed files and the user's pending drafts. Only reads.
    public static func target(of mergeRequest: String) async throws -> CommentTarget {
        guard case .mergeRequest(let project?, let iid) = try? ReviewRequest.parse(mergeRequest) else {
            throw UserFacingError("报告里的 MR 链接不是可识别的 GitLab 地址。")
        }
        let glab = try locate()
        let base = "projects/\(project.apiPath)/merge_requests/\(iid)"
        do {
            let mr = try JSONDecoder().decode(MergeRequest.self, from: await AssignedReviews.run(glab, project.host, base))
            guard mr.state == "opened" else { throw UserFacingError("这个 MR 已经\(mr.state == "merged" ? "合并" : "关闭")，不再发评论。") }
            let diffs = try JSONDecoder().decode([Diff].self, from: await AssignedReviews.run(
                glab, project.host, base + "/diffs?per_page=100"))
            let drafts = try JSONDecoder().decode([Draft].self, from: await AssignedReviews.run(
                glab, project.host, base + "/draft_notes"))
            return CommentTarget(project: project, iid: iid, baseSHA: mr.diff_refs.base_sha,
                                 startSHA: mr.diff_refs.start_sha, headSHA: mr.diff_refs.head_sha,
                                 files: diffs.filter { !$0.deleted_file }.map {
                                     DiffFile(newPath: $0.new_path, oldPath: $0.old_path, diff: $0.diff)
                                 },
                                 pendingDrafts: drafts.count)
        } catch let failure as UserFacingError {
            throw failure
        } catch {
            throw UserFacingError("读不到这个 MR 的改动。请检查公司网络和 glab 登录状态（\(project.host)）。")
        }
    }

    /// Posts the chosen ones as drafts, a line comment falling back to a thread when
    /// GitLab will not place it, then publishes them together. Drafts made before a
    /// failure are deleted again. Returns how many went out on a line.
    @discardableResult
    public static func publish(_ chosen: [CommentCandidate], to target: CommentTarget) async throws -> Int {
        guard target.pendingDrafts == 0 else {
            throw UserFacingError("你在这个 MR 上还有 \(target.pendingDrafts) 条没发布的草稿评论。请先在 GitLab 上发布或删除，免得一起发出去。")
        }
        let glab = try locate()
        let base = "projects/\(target.project.apiPath)/merge_requests/\(target.iid)/draft_notes"
        var made: [Int] = []
        var onLines = 0
        var publishing = false
        do {
            for candidate in chosen {
                if let position = candidate.position {
                    do {
                        made.append(try await create(candidate.note, at: position, target, glab, base))
                        onLines += 1
                        continue
                    } catch is UserFacingError {
                        // GitLab answered and would not place it on the line: a thread instead.
                        // A timeout is not an answer, and the draft may exist.
                    }
                }
                made.append(try await create(candidate.note, at: nil, target, glab, base))
            }
            publishing = true
            _ = try await post(glab, target.project.host, base + "/bulk_publish", body: [:])
        } catch {
            // A publish that timed out may have gone through: the drafts left tell.
            let remaining = publishing ? try? await draftIDs(target, glab, base) : Set(made)
            switch afterFailedPublish(made: made, remaining: remaining) {
            case .published:
                return onLines
            case .withdraw(let ids):
                for id in ids {
                    _ = try? await AssignedReviews.run(glab, target.project.host, base + "/\(id)", method: "DELETE")
                }
                throw UserFacingError("没能发到 GitLab，已撤回这次建的草稿。请检查公司网络和 glab 登录状态后重试。")
            case .unknown:
                throw UserFacingError("不确定评论有没有发到 GitLab：请打开 MR 看一眼。没发出去的会留在你的草稿评论里，在 GitLab 上发布或删除即可，不要直接重试。")
            }
        }
        return onLines
    }

    public enum FailedPublish: Equatable {
        case published
        /// These drafts are still there: delete them.
        case withdraw([Int])
        /// The drafts could not be listed.
        case unknown
    }

    /// After a failure, what became of the drafts `made`, given those still `remaining`
    /// (nil when they could not be listed).
    static func afterFailedPublish(made: [Int], remaining: Set<Int>?) -> FailedPublish {
        guard let remaining else { return .unknown }
        let left = made.filter(remaining.contains)
        return left.isEmpty ? .published : .withdraw(left)
    }

    private static func draftIDs(_ target: CommentTarget, _ glab: URL, _ base: String) async throws -> Set<Int> {
        Set(try JSONDecoder().decode([Draft].self, from: await AssignedReviews.run(glab, target.project.host, base)).map(\.id))
    }

    private static func create(_ note: String, at position: DiffPosition?, _ target: CommentTarget, _ glab: URL,
                               _ base: String) async throws -> Int {
        var body: [String: Any] = ["note": note]
        if let position {
            var place: [String: Any] = [
                "position_type": "text", "base_sha": target.baseSHA, "start_sha": target.startSHA,
                "head_sha": target.headSHA, "new_path": position.newPath, "old_path": position.oldPath,
                "new_line": position.newLine,
            ]
            if let old = position.oldLine { place["old_line"] = old }
            body["position"] = place
        }
        let data = try await post(glab, target.project.host, base, body: body)
        return try JSONDecoder().decode(Draft.self, from: data).id
    }

    private static func post(_ glab: URL, _ host: String, _ path: String, body: [String: Any]) async throws -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("agentbell-comment-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: body).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return try await AssignedReviews.run(glab, host, path, method: "POST", input: file)
    }

    private static func locate() throws -> URL {
        guard let glab = CommandLineTool.locateGlab() else {
            throw UserFacingError(CommandLineTool.glabMissing())
        }
        return glab
    }

    private struct MergeRequest: Decodable {
        struct Refs: Decodable {
            let base_sha: String
            let start_sha: String
            let head_sha: String
        }
        let state: String
        let diff_refs: Refs
    }
    private struct Diff: Decodable {
        let new_path: String
        let old_path: String
        let deleted_file: Bool
        let diff: String
    }
    private struct Draft: Decodable { let id: Int }
}

/// Which findings of each review went to GitLab, and when.
public struct CommentLog: Sendable {
    public let file: URL

    public static var defaultFile: URL {
        BellPaths.supportDirectory.appendingPathComponent("GitLab Comments.json")
    }

    public init(file: URL = CommentLog.defaultFile) {
        self.file = file
    }

    /// Candidate ids posted, with when, by review id. A file that does not read is set
    /// aside rather than overwritten by the next `add`.
    public func load() -> [String: [String: Date]] {
        do {
            return try PeerJSON.decoder.decode([String: [String: Date]].self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        } catch {
            SavedState.setAside(file, after: error)
            return [:]
        }
    }

    @discardableResult
    public func add(_ ids: [String], for reviewID: String, at date: Date = Date()) throws -> [String: [String: Date]] {
        var posted = load()
        for id in ids { posted[reviewID, default: [:]][id] = date }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PeerJSON.encoder.encode(posted).write(to: file, options: .atomic)
        return posted
    }
}
