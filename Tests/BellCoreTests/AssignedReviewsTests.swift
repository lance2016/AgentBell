import Foundation
import Testing
@testable import BellCore

struct AssignedReviewsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let url = "https://gitlab.example.com/group/robot/-/merge_requests/739"

    private func request(head: String = "new", updated: TimeInterval = 0, draft: Bool = false) -> AssignedMergeRequest {
        AssignedMergeRequest(url: url, iid: 739, project: "group/robot", title: "t", authorName: "李四",
                             authorUsername: "lisi", head: head, updatedAt: now.addingTimeInterval(updated),
                             isDraft: draft)
    }

    private func record(_ id: String, mergeRequest: String?, head: String, finished: TimeInterval) -> ReviewRecord {
        var object: [String: Any] = [
            "id": id, "repository": "/work/robot", "sourceBranch": "feat/x", "targetBranch": "main", "head": head,
            "model": "", "focus": "", "startedAt": "2026-11-27T02:00:00Z",
            "finishedAt": ISO8601DateFormatter().string(from: now.addingTimeInterval(finished)), "checkout": "/tmp/c",
        ]
        object["mergeRequest"] = mergeRequest
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try! decoder.decode(ReviewRecord.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test func readsOnlyTheHostNamesFromGlabsConfig() {
        let config = """
        git_protocol: ssh
        host: gitlab.com
        hosts:
            gitlab.com:
                api_protocol: https
                token: secret
            # a comment
            git.example.com:
                token: secret
                user: someone
        check_update: true
        other:
            not-a-host:
        """
        #expect(AssignedReviews.hosts(inConfig: config) == ["gitlab.com", "git.example.com"])
        #expect(AssignedReviews.hosts(inConfig: "host: gitlab.com\n").isEmpty)
    }

    @Test func listsOthersMRsNewestDataFirst() throws {
        let json = """
        [{"iid":739,"title":"fix:\\nvoice","web_url":"\(url)","sha":"d588","updated_at":"2026-12-04T06:17:09.696Z",
          "draft":false,"author":{"username":"lisi","name":"李四"}},
         {"iid":1365,"title":"mine","web_url":"https://gitlab.example.com/group/backend/-/merge_requests/1365",
          "sha":"8f5b","updated_at":"2026-12-02T07:44:56Z","draft":false,"author":{"username":"me","name":"Me"}},
         {"iid":12,"title":"old","web_url":"https://gitlab.example.com/group/data/-/merge_requests/12",
          "sha":"5542","updated_at":"2025-09-22T07:11:37Z","work_in_progress":true,"author":{"username":"x"}}]
        """
        let listed = try #require(AssignedReviews.decode(Data(json.utf8), me: "me"))
        #expect(listed.map(\.iid) == [739, 12])
        #expect(listed[0].title == "fix: voice")
        #expect(listed[0].project == "group/robot" && listed[0].repositoryName == "robot")
        #expect(listed[0].author == "李四（lisi）")
        #expect(listed[1].isDraft && listed[1].author == "x")
        #expect(AssignedReviews.decode(Data("{}".utf8), me: "me") == nil)
    }

    @Test func standingFollowsTheReportsForThisMR() {
        let other = record("o", mergeRequest: "https://gitlab.example.com/group/robot/-/merge_requests/1", head: "new",
                           finished: 0)
        #expect(AssignedReviews.standing(of: request(), in: [other]) == .unreviewed)
        let old = record("a", mergeRequest: url, head: "old", finished: 0)
        #expect(AssignedReviews.standing(of: request(), in: [other, old]) == .updated(reportID: "a"))
        let current = record("b", mergeRequest: url + "/diffs", head: "new", finished: -60)
        #expect(AssignedReviews.standing(of: request(), in: [old, current]) == .reviewed(reportID: "b"))
    }

    @Test func onlyRecentUnreviewedMRsWait() {
        #expect(AssignedReviews.waits(request(), standing: .unreviewed, now: now))
        #expect(AssignedReviews.waits(request(), standing: .updated(reportID: "a"), now: now))
        #expect(!AssignedReviews.waits(request(), standing: .reviewed(reportID: "a"), now: now))
        #expect(!AssignedReviews.waits(request(draft: true), standing: .unreviewed, now: now))
        #expect(!AssignedReviews.waits(request(updated: -15 * 24 * 3600), standing: .unreviewed, now: now))
    }
}
