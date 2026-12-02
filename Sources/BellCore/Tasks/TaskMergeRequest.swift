import Foundation

/// The merge request submitted from a task, kept in `task.json` so the task links to it.
public struct TaskMergeRequest: Sendable, Equatable, Codable {
    public let url: String
    public let sourceBranch: String
    public let targetBranch: String
    /// When it was created or last updated from the task.
    public let at: Date

    public init(url: String, sourceBranch: String, targetBranch: String, at: Date) {
        self.url = url
        self.sourceBranch = sourceBranch
        self.targetBranch = targetBranch
        self.at = at
    }

    /// The `!number` GitLab shows, from the end of the link.
    public var number: Int? {
        guard let marker = url.range(of: "/-/merge_requests/") else { return nil }
        return Int(url[marker.upperBound...].prefix { $0.isNumber })
    }
}
