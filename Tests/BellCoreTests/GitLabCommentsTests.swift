import Foundation
import Testing
@testable import BellCore

struct GitLabCommentsTests {
    /// bulk_publish may time out after GitLab published: the drafts left say which it was.
    @Test func aFailedPublishIsJudgedByTheDraftsLeft() {
        #expect(GitLabComments.afterFailedPublish(made: [1, 2], remaining: []) == .published)
        #expect(GitLabComments.afterFailedPublish(made: [1, 2], remaining: [7]) == .published)
        #expect(GitLabComments.afterFailedPublish(made: [1, 2], remaining: [1, 2, 7]) == .withdraw([1, 2]))
        #expect(GitLabComments.afterFailedPublish(made: [1, 2], remaining: [2]) == .withdraw([2]))
        #expect(GitLabComments.afterFailedPublish(made: [1, 2], remaining: nil) == .unknown)
    }

    /// What was posted is not wiped by the next post when the log does not read.
    @Test func aLogThatDoesNotReadIsKeptAside() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = CommentLog(file: folder.appendingPathComponent("GitLab Comments.json"))
        let damaged = Data("{\"r1\": {\"c1\"".utf8)
        try damaged.write(to: log.file)
        try log.add(["c2"], for: "r2")
        #expect(log.load().keys.sorted() == ["r2"])
        let aside = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains(".corrupted-") }
        try #require(aside.count == 1)
        #expect(try Data(contentsOf: folder.appendingPathComponent(aside[0])) == damaged)
    }

    private let report = """
    ## Review
    - MR https://git.example.com/group/shop/-/merge_requests/12
    - 审查范围 feat/cart → main
    - 源提交 aaa111

    # 审查报告

    ## 结论

    没有 P0 或 P1 问题。

    ---

    ## P2

    ### P2-1 重试会重复写入

    - **位置**：
      - `shop/cart/service.py:42-44`
      - `cart/api.py:10`
    - **现象**：重试时没有幂等键。
    - **建议**：加上幂等键。

    ## P3

    ### P3-1 文档没跟上

    **位置**：`README.md:3`，以及 `docs/a.md:1`

    **说明**：补一句。

    ## P3-2　缺少测试

    没有覆盖重试。

    ## 需要确认

    - 线上是否开了重试
    """

    private let diff = """
    @@ -40,4 +40,5 @@ def add(item):
         a = 1
    -    b = 2
    +    b = 3
    +    c = 4
         return a
    """

    private func target(head: String = "aaa111", files: [DiffFile]? = nil) -> CommentTarget {
        let project = ReviewProject(host: "git.example.com", path: "group/shop")!
        return CommentTarget(project: project, iid: 12, baseSHA: "base", startSHA: "start", headSHA: head,
                             files: files ?? [DiffFile(newPath: "shop/cart/service.py", oldPath: "shop/cart/service.py",
                                                       diff: diff)],
                             pendingDrafts: 0)
    }

    @Test func reportsSplitIntoTheirConclusionAndFindings() {
        let (summary, findings) = ReviewFindings.parse(report)
        #expect(summary == "没有 P0 或 P1 问题。")
        #expect(findings.map(\.id) == ["P2-1", "P3-1", "P3-2"])
        #expect(findings.map(\.severity) == [2, 3, 3])
        #expect(findings[0].title == "重试会重复写入" && findings[2].title == "缺少测试")
        #expect(findings[0].body.hasSuffix("加上幂等键。") && !findings[0].body.contains("P3"))
        #expect(findings[2].body == "没有覆盖重试。")
        #expect(findings[0].locations == [CodeLocation(path: "shop/cart/service.py", start: 42, end: 44),
                                          CodeLocation(path: "cart/api.py", start: 10, end: 10)])
        #expect(findings[1].locations.map(\.path) == ["README.md", "docs/a.md"])
        #expect(findings[2].locations.isEmpty)
    }

    @Test func diffsKnowWhichLinesTheyShow() {
        let lines = DiffFile.lines(in: diff)
        #expect(lines[40] == .some(40))
        #expect(lines[41] == .some(nil) && lines[42] == .some(nil))
        #expect(lines[43] == .some(42))
        #expect(lines[44] == nil)
    }

    @Test func aFindingSitsOnItsFirstAddedLineOrFallsBack() {
        let file = DiffFile(newPath: "shop/cart/service.py", oldPath: "shop/cart/service.py", diff: diff)
        let added = DiffAnchor.position(for: [CodeLocation(path: "cart/service.py", start: 40, end: 44)], in: [file])
        #expect(added == DiffPosition(newPath: "shop/cart/service.py", oldPath: "shop/cart/service.py",
                                      newLine: 41, oldLine: nil))
        let context = DiffAnchor.position(for: [CodeLocation(path: "shop/cart/service.py", start: 43, end: 50)], in: [file])
        #expect(context?.newLine == 43 && context?.oldLine == 42)
        #expect(DiffAnchor.position(for: [CodeLocation(path: "service.py", start: 90, end: 91)], in: [file]) == nil)
        let twin = DiffFile(newPath: "admin/service.py", oldPath: "admin/service.py", diff: diff)
        #expect(DiffAnchor.position(for: [CodeLocation(path: "service.py", start: 41, end: 41)], in: [file, twin]) == nil)
    }

    @Test func candidatesSayHowEachWouldBePosted() {
        let current = GitLabComments.candidates(report: report, reviewedHead: "aaa111", target: target())
        #expect(current.map(\.id) == [CommentCandidate.summaryID, "P2-1", "P3-1", "P3-2"])
        #expect(current[1].position?.newLine == 42 && current[1].fallback == nil)
        #expect(current[1].note.hasPrefix("**P2-1 重试会重复写入**\n\n- **位置**"))
        #expect(current[2].position == nil && current[2].fallback == "位置不在这次改动里，作为讨论发出")
        #expect(current[3].position == nil && current[3].fallback == nil)

        let moved = GitLabComments.candidates(report: report, reviewedHead: "aaa111", target: target(head: "bbb222"))
        #expect(moved[1].position == nil && moved[1].fallback?.contains("新提交") == true)
    }
}
