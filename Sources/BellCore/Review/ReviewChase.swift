import BellSupport
import Foundation

/// 催审查: the user's own open MRs, the reviewers who have not reviewed them yet, and the
/// Feishu address each reviewer is reached at. Reviewers need not run LUMO: they get a
/// card in Feishu, found by their company email.
public enum ReviewChase {
    /// One reviewer of one MR, with what GitLab says they did.
    public struct Reviewer: Sendable, Equatable {
        public let username: String
        public let name: String
        /// They approved the MR on GitLab.
        public let approved: Bool

        public init(username: String, name: String, approved: Bool) {
            self.username = username
            self.name = name
            self.approved = approved
        }

        public var displayName: String { name.isEmpty ? username : name }
        /// `name（username）`, the way report headers write people.
        public var text: String { name.isEmpty || name == username ? username : "\(name)（\(username)）" }
    }

    /// An open MR of the user's that names reviewers.
    public struct Request: Sendable, Equatable {
        public let url: String
        public let iid: Int
        public let title: String
        /// The source branch's latest commit.
        public let head: String
        public let reviewers: [Reviewer]

        public init(url: String, iid: Int, title: String, head: String, reviewers: [Reviewer]) {
            self.url = url
            self.iid = iid
            self.title = title
            self.head = head
            self.reviewers = reviewers
        }
    }

    /// One reviewer and the MRs they still owe a review, as the list card shows them.
    public struct Group: Sendable, Equatable {
        public let reviewer: Reviewer
        public let requests: [Request]
        /// Nil when a reminder may go now; else when it may, since one went a moment ago
        /// or today's are used up.
        public let nextAllowed: Date?

        public init(reviewer: Reviewer, requests: [Request], nextAllowed: Date?) {
            self.reviewer = reviewer
            self.requests = requests
            self.nextAllowed = nextAllowed
        }

        public var canSend: Bool { nextAllowed == nil }
    }

    /// The reviewers to remind, by username in a steady order, with the MRs each still owes.
    /// `isDone` says a reviewer has dealt with an MR at its latest commit in a way GitLab
    /// does not show: a report they sent back, or 「已看过」 on a card. Approving on GitLab
    /// always counts. `sent` are the reminders of the last day, `person` = `key(of:)`.
    public static func plan(_ requests: [Request], me: Set<String> = [], sent: [NudgeNote] = [], now: Date = Date(),
                            isDone: (Request, Reviewer) -> Bool = { _, _ in false }) -> [Group] {
        var owed: [String: (reviewer: Reviewer, requests: [Request])] = [:]
        for request in requests {
            for reviewer in request.reviewers where !me.contains(reviewer.username) {
                guard !reviewer.approved, !isDone(request, reviewer) else { continue }
                owed[reviewer.username, default: (reviewer, [])].requests.append(request)
            }
        }
        return owed.keys.sorted().compactMap { username in
            guard let entry = owed[username] else { return nil }
            // The latest any of their MRs may go again: one card carries them all.
            let waits = entry.requests.compactMap {
                NudgePolicy.nextAllowed(sent, mergeRequest: $0.url, to: key(of: username), now: now)
            }
            return Group(reviewer: entry.reviewer, requests: entry.requests, nextAllowed: waits.max())
        }
    }

    /// How a Feishu reminder is kept in the nudge log, apart from LAN nudges, which go by device.
    public static func key(of username: String) -> String { "feishu:\(username)" }

    /// The reviewer's company email: one set for them by hand, else the GitLab username at
    /// the company's domain, as LDAP accounts are named. Nil when neither is known.
    public static func email(of username: String, domain: String, overrides: [String: String]) -> String? {
        if let own = overrides[username.lowercased()], own.contains("@") { return own }
        let domain = domain.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        guard !domain.isEmpty, domain.contains(".") else { return nil }
        return "\(username)@\(domain)"
    }

    /// The 单独设置邮箱 box: one `username email` per line, spaces, commas or tabs between.
    /// Lines that do not read are left out.
    public static func parseOverrides(_ text: String) -> [String: String] {
        var found: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "，" }).map(String.init)
            guard parts.count == 2, !parts[0].contains("@"), parts[1].contains("@") else { continue }
            found[parts[0].lowercased()] = parts[1]
        }
        return found
    }

    // MARK: GitLab

    /// The user's open, non-draft MRs that name reviewers, on each host glab is logged in
    /// to, with what each reviewer did; and the user's usernames. Only reads.
    public static func fetch() async throws -> (requests: [Request], usernames: Set<String>) {
        guard let glab = CommandLineTool.locateGlab() else {
            throw UserFacingError(CommandLineTool.glabMissing())
        }
        let hosts = AssignedReviews.configFiles.lazy
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .map(AssignedReviews.hosts(inConfig:))
            .first { !$0.isEmpty } ?? []
        guard !hosts.isEmpty else { throw UserFacingError("glab 还没有登录 GitLab：请先运行 glab auth login。") }
        var found: [Request] = []
        var usernames: Set<String> = []
        for host in hosts {
            guard let data = try? await AssignedReviews.run(glab, host, "user"),
                  let me = try? JSONDecoder().decode(Person.self, from: data) else { continue }
            usernames.insert(me.username)
            let path = "merge_requests?author_username=\(me.username)&state=opened&scope=all&per_page=100"
            guard let data = try? await AssignedReviews.run(glab, host, path), let listed = decodeList(data) else {
                throw UserFacingError("查不到 \(host) 上你提的 MR。请检查公司网络和 glab 登录状态。")
            }
            found += await withTaskGroup(of: Request?.self) { group in
                for item in listed {
                    group.addTask {
                        let path = "projects/\(item.projectID)/merge_requests/\(item.request.iid)/reviewers"
                        // Without the states, everyone listed is reminded: better than no one.
                        guard let data = try? await AssignedReviews.run(glab, host, path),
                              let reviewers = decodeReviewers(data) else { return item.request }
                        return Request(url: item.request.url, iid: item.request.iid, title: item.request.title,
                                       head: item.request.head, reviewers: reviewers)
                    }
                }
                var requests: [Request] = []
                for await request in group { if let request { requests.append(request) } }
                return requests
            }
        }
        guard !usernames.isEmpty else { throw UserFacingError("连不上 GitLab。请检查公司网络和 glab 登录状态（\(hosts.joined(separator: "、"))）。") }
        return (found.sorted { $0.url < $1.url }, usernames)
    }

    private struct Person: Decodable {
        let username: String
        let name: String?
    }

    /// GitLab's MR list: those that are not drafts and name reviewers, without their states.
    static func decodeList(_ data: Data) -> [(projectID: Int, request: Request)]? {
        struct Listed: Decodable {
            let iid: Int
            let project_id: Int
            let title: String
            let web_url: String
            let sha: String?
            let draft: Bool?
            let work_in_progress: Bool?
            let reviewers: [Person]?
        }
        guard let listed = try? JSONDecoder().decode([Listed].self, from: data) else { return nil }
        return listed.compactMap { item in
            let reviewers = (item.reviewers ?? []).map { Reviewer(username: $0.username, name: $0.name ?? "", approved: false) }
            guard !(item.draft ?? item.work_in_progress ?? false), !reviewers.isEmpty else { return nil }
            let title = item.title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            return (item.project_id, Request(url: item.web_url, iid: item.iid, title: title, head: item.sha ?? "",
                                             reviewers: reviewers))
        }
    }

    /// `GET …/merge_requests/:iid/reviewers`: each reviewer with their state, such as
    /// `unreviewed`, `review_started` or `approved`.
    static func decodeReviewers(_ data: Data) -> [Reviewer]? {
        struct Entry: Decodable {
            let user: Person
            let state: String?
        }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return nil }
        return entries.map { Reviewer(username: $0.user.username, name: $0.user.name ?? "", approved: $0.state == "approved") }
    }
}
