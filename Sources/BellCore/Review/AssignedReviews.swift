import BellSupport
import Foundation

/// An open MR that names the user as a reviewer, as GitLab lists it.
public struct AssignedMergeRequest: Sendable, Equatable, Identifiable {
    public let url: String
    public let iid: Int
    /// `group/project`, from the MR's link.
    public let project: String
    public let title: String
    public let authorName: String
    public let authorUsername: String
    /// The source branch's latest commit.
    public let head: String
    public let updatedAt: Date
    public let isDraft: Bool

    public var id: String { url }
    public var repositoryName: String { project.split(separator: "/").last.map(String.init) ?? project }
    /// `name（username）`, the way report headers write an MR's author.
    public var author: String {
        authorName.isEmpty || authorName == authorUsername ? authorUsername : "\(authorName)（\(authorUsername)）"
    }

    public init(url: String, iid: Int, project: String, title: String, authorName: String, authorUsername: String,
                head: String, updatedAt: Date, isDraft: Bool) {
        self.url = url
        self.iid = iid
        self.project = project
        self.title = title
        self.authorName = authorName
        self.authorUsername = authorUsername
        self.head = head
        self.updatedAt = updatedAt
        self.isDraft = isDraft
    }
}

/// Where the user stands on an assigned MR, judged from the reports saved on this Mac.
public enum ReviewStanding: Equatable, Sendable {
    case unreviewed
    /// Reviewed, and the author has pushed since: the latest report's id.
    case updated(reportID: String)
    /// A report covers the MR's latest commit.
    case reviewed(reportID: String)
    /// A review of it runs in this run of the app: the job's id.
    case reviewing(jobID: String)
    /// Its review failed in this run and waits to be retried or removed: the job's id.
    case failed(jobID: String)
    /// Marked handled, as after reviewing it on GitLab, at its latest commit: it comes
    /// back once the author pushes.
    case handled

    public var reportID: String? {
        switch self {
        case .unreviewed, .reviewing, .failed, .handled: nil
        case .updated(let id), .reviewed(let id): id
        }
    }
}

/// 待我审查: the open MRs on the user's GitLab hosts that name them as a reviewer.
public enum AssignedReviews {
    /// An MR waits on the user while it is not a draft, has no report for its latest
    /// commit and has changed this recently; the rest are folded away.
    public static let recentDays = 14

    /// `jobs` are the reviews running or failed in this run, newest first; `handledHead` is
    /// the commit the MR was marked handled at, if it was.
    public static func standing(of request: AssignedMergeRequest, in records: [ReviewRecord],
                                jobs: [(id: String, request: ReviewRequest, running: Bool)] = [],
                                handledHead: String? = nil) -> ReviewStanding {
        let target = try? ReviewRequest.parse(request.url)
        let ownJobs = jobs.filter { $0.request == target }
        if let running = ownJobs.first(where: \.running) { return .reviewing(jobID: running.id) }
        let reports = records
            .filter { record in record.mergeRequest.flatMap { try? ReviewRequest.parse($0) } == target }
            .sorted { $0.finishedAt > $1.finishedAt }
        if let current = reports.first(where: { $0.head == request.head }) { return .reviewed(reportID: current.id) }
        if handledHead == request.head { return .handled }
        if let failed = ownJobs.first { return .failed(jobID: failed.id) }
        return reports.first.map { .updated(reportID: $0.id) } ?? .unreviewed
    }

    public static func waits(_ request: AssignedMergeRequest, standing: ReviewStanding, now: Date = Date()) -> Bool {
        if request.isDraft { return false }
        switch standing {
        case .reviewed, .reviewing, .handled: return false
        case .unreviewed, .updated, .failed: break
        }
        return now.timeIntervalSince(request.updatedAt) < TimeInterval(recentDays) * 24 * 3600
    }

    /// Asks each GitLab host glab is logged in to, for the MRs and the user's username
    /// there. Only reads.
    public static func fetch() async throws -> (requests: [AssignedMergeRequest], usernames: [String]) {
        guard let glab = CommandLineTool.locateGlab() else {
            throw UserFacingError(CommandLineTool.glabMissing())
        }
        let hosts = configFiles.lazy
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .map(hosts(inConfig:))
            .first { !$0.isEmpty } ?? []
        guard !hosts.isEmpty else { throw UserFacingError("glab 还没有登录 GitLab：请先运行 glab auth login。") }
        var found: [AssignedMergeRequest] = []
        var usernames: [String] = []
        for host in hosts {
            guard let me = try? await api(User.self, glab, host, "user") else { continue }
            usernames.append(me.username)
            let path = "merge_requests?reviewer_username=\(encoded(me.username))&state=opened&scope=all&per_page=100"
            guard let data = try? await run(glab, host, path), let listed = decode(data, me: me.username) else {
                throw UserFacingError("查不到 \(host) 上等你审查的 MR。请检查公司网络和 glab 登录状态。")
            }
            found += listed
        }
        guard !usernames.isEmpty else { throw UserFacingError("连不上 GitLab。请检查公司网络和 glab 登录状态（\(hosts.joined(separator: "、"))）。") }
        return (found.sorted { $0.updatedAt > $1.updatedAt }, usernames)
    }

    /// GitLab's MR list, without the user's own MRs.
    static func decode(_ data: Data, me: String) -> [AssignedMergeRequest]? {
        guard let listed = try? JSONDecoder().decode([Listed].self, from: data) else { return nil }
        return listed.compactMap { item in
            guard item.author.username != me,
                  case .mergeRequest(let project?, _) = try? ReviewRequest.parse(item.web_url),
                  let updated = gitLabDate(item.updated_at) else { return nil }
            return AssignedMergeRequest(
                url: item.web_url, iid: item.iid, project: project.path,
                title: item.title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces),
                authorName: item.author.name ?? "", authorUsername: item.author.username,
                head: item.sha ?? "", updatedAt: updated, isDraft: item.draft ?? item.work_in_progress ?? false
            )
        }
    }

    /// The hosts under `hosts:` in glab's config.yml. Only their names are read.
    static func hosts(inConfig text: String) -> [String] {
        var hosts: [String] = []
        var inHosts = false
        for line in text.components(separatedBy: .newlines) {
            if line.hasPrefix("hosts:") { inHosts = true; continue }
            guard inHosts, !line.trimmingCharacters(in: .whitespaces).isEmpty,
                  !line.trimmingCharacters(in: .whitespaces).hasPrefix("#") else { continue }
            guard line.hasPrefix(" ") else { break }
            let indent = line.prefix { $0 == " " }.count
            let key = line.trimmingCharacters(in: .whitespaces)
            if indent == 4, key.hasSuffix(":"), !key.dropLast().contains(" ") { hosts.append(String(key.dropLast())) }
        }
        return hosts
    }

    /// Where glab keeps config.yml on a Mac.
    static var configFiles: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var folders: [URL] = []
        if let custom = ProcessInfo.processInfo.environment["GLAB_CONFIG_DIR"], !custom.isEmpty {
            folders.append(URL(fileURLWithPath: custom))
        }
        folders.append(home.appendingPathComponent("Library/Application Support/glab-cli"))
        folders.append(home.appendingPathComponent(".config/glab-cli"))
        return folders.map { $0.appendingPathComponent("config.yml") }
    }

    // MARK: - GitLab API

    private struct User: Decodable { let username: String }
    private struct Author: Decodable {
        let username: String
        let name: String?
    }
    private struct Listed: Decodable {
        let iid: Int
        let title: String
        let web_url: String
        let sha: String?
        let updated_at: String
        let draft: Bool?
        let work_in_progress: Bool?
        let author: Author
    }

    private static func api<T: Decodable>(_ type: T.Type, _ glab: URL, _ host: String, _ path: String) async throws -> T {
        try await JSONDecoder().decode(T.self, from: run(glab, host, path))
    }

    /// `glab api` on `host`, for its output; throws when it fails. `input` is a JSON body.
    static func run(_ glab: URL, _ host: String, _ path: String, method: String = "GET",
                    input: URL? = nil) async throws -> Data {
        var arguments = ["api", "--hostname", host, path]
        if method != "GET" { arguments += ["--method", method] }
        if let input { arguments += ["--input", input.path, "--header", "Content-Type: application/json"] }
        let output = try await ProcessRunner.run(
            glab, arguments: arguments,
            environment: ClaudeCLI.environment(for: glab), timeout: 25,
            currentDirectory: FileManager.default.homeDirectoryForCurrentUser
        )
        guard output.exitCode == 0 else {
            log.error("glab api \(path) on \(host) failed: \(output.standardError.split(whereSeparator: \.isNewline).last ?? "")")
            throw UserFacingError("glab api failed")
        }
        return output.standardOutput
    }

    private static func gitLabDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    private static func encoded(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? value
    }

    private static let log = AppLog("assigned-reviews")
}
