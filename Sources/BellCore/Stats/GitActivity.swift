import BellSupport
import Foundation

/// The user's own commits in a period, on every branch of the projects they worked on.
/// Git keeps them, so these are counted when shown and never stored.
public struct GitActivity: Sendable, Equatable {
    public var commits = 0
    public var added = 0
    public var deleted = 0
    /// Commits by day, as `StatsDay.key`.
    public var commitsByDay: [String: Int] = [:]

    public init() {}

    public static func collect(roots: [String], interval: DateInterval, calendar: Calendar = StatsDay.calendar) async -> GitActivity {
        guard let git = try? CommandLineTool.gitExecutable() else { return GitActivity() }
        var activity = GitActivity()
        for root in roots where FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(".git")) {
            guard let email = await output(git, root, ["config", "user.email"])?
                .trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty,
                  let log = await output(git, root, [
                      // Branches and remotes: `--all` would count each stash as a commit.
                      "log", "--branches", "--remotes", "--no-merges", "--numstat", "--format=@%ct",
                      "--fixed-strings", "--author=\(authorPattern(email))",
                      "--since=\(Int(interval.start.timeIntervalSince1970))",
                      "--until=\(Int(interval.end.timeIntervalSince1970))",
                  ])
            else { continue }
            activity.add(parse(log, calendar: calendar))
        }
        return activity
    }

    /// `--author` matches anywhere in `Name <address>`: the address alone would also match
    /// a colleague whose address ends the same way. Matched as a fixed string.
    static func authorPattern(_ email: String) -> String {
        "<\(email)>"
    }

    /// `git log --format=@%ct --numstat`: a `@<seconds>` line per commit, then a line per
    /// file of added and deleted lines (`-` for a binary file).
    static func parse(_ log: String, calendar: Calendar) -> GitActivity {
        var activity = GitActivity()
        for line in log.split(separator: "\n") {
            if line.hasPrefix("@"), let seconds = TimeInterval(line.dropFirst()) {
                activity.commits += 1
                activity.commitsByDay[StatsDay.key(Date(timeIntervalSince1970: seconds), calendar: calendar), default: 0] += 1
                continue
            }
            let fields = line.split(separator: "\t", maxSplits: 2)
            guard fields.count == 3 else { continue }
            activity.added += Int(fields[0]) ?? 0
            activity.deleted += Int(fields[1]) ?? 0
        }
        return activity
    }

    mutating func add(_ other: GitActivity) {
        commits += other.commits
        added += other.added
        deleted += other.deleted
        commitsByDay.merge(other.commitsByDay, uniquingKeysWith: +)
    }

    private static func output(_ git: URL, _ root: String, _ arguments: [String]) async -> String? {
        guard let result = try? await ProcessRunner.run(git, arguments: ["-C", root] + arguments,
                                                        environment: ClaudeCLI.environment(for: git), timeout: 20),
              result.exitCode == 0
        else { return nil }
        return String(decoding: result.standardOutput, as: UTF8.self)
    }
}
