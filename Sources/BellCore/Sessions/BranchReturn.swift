import Foundation

/// Going back to a session whose checkout has since moved to another branch, as when
/// sessions share one checkout and another of them switched it.
public enum BranchReturn {
    public enum Verdict: Sendable, Equatable {
        /// On the session's branch, or the session has none to go back to.
        case onBranch
        case canSwitch
        /// Switching now would hurt other work, for these reasons.
        case blocked([String])
    }

    /// `others` are the titles of the other open sessions in the same checkout.
    public static func verdict(sessionBranch: String?, current: String?, changedFiles: Int,
                               others: [String]) -> Verdict {
        guard let sessionBranch, sessionBranch != current else { return .onBranch }
        var reasons: [String] = []
        if changedFiles > 0 {
            reasons.append("工作区有 \(changedFiles) 个未提交的改动，切换会把它们带到另一个分支。")
        }
        if !others.isEmpty {
            reasons.append("同一目录还有会话在运行（\(others.joined(separator: "、"))），切换会改掉它们正在用的文件。")
        }
        return reasons.isEmpty ? .canSwitch : .blocked(reasons)
    }
}
