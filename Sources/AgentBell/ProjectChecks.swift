import Foundation

/// 推送前检查: one shell command per repository, usually the format check its pipeline
/// starts with, run before AgentBell pushes it (推送, 强制推送) and before 提交 MR, whose
/// form runs it as one of its 提交前检查. Kept in AgentBell's defaults, never in the repository,
/// keyed by the repository's common git folder so its worktrees share it. None by default.
enum ProjectChecks {
    private static let defaultsKey = "projectChecks"

    static func command(for repositoryKey: String) -> String? {
        let saved = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
        return saved[repositoryKey].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// An empty command removes the check.
    static func set(_ command: String, for repositoryKey: String) {
        var saved = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        saved[repositoryKey] = trimmed.isEmpty ? nil : trimmed
        UserDefaults.standard.set(saved, forKey: defaultsKey)
    }
}
