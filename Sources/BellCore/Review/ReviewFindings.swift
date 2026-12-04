import Foundation

/// A line range a report points at, such as `voice/adapters.py:809-817`.
public struct CodeLocation: Sendable, Equatable {
    public let path: String
    public let start: Int
    public let end: Int

    public init(path: String, start: Int, end: Int) {
        self.path = path
        self.start = start
        self.end = max(start, end)
    }
}

/// One finding of a review report, such as `### P2-1 …` and what follows it.
public struct ReviewFinding: Sendable, Equatable, Identifiable {
    /// `P2-1`.
    public let id: String
    public let severity: Int
    public let title: String
    /// The Markdown under its heading.
    public let body: String
    /// From its 位置 line, in the order written.
    public let locations: [CodeLocation]
}

/// Splits a report into its conclusion and findings. Reports are written by a model, so
/// headings vary: `## P3-1　…` and `### P2-1 …` under `## P2` both count.
public enum ReviewFindings {
    public static func parse(_ report: String) -> (summary: String?, findings: [ReviewFinding]) {
        let lines = report.components(separatedBy: "\n")
        var findings: [ReviewFinding] = []
        var summary: String?
        for (index, line) in lines.enumerated() {
            guard let heading = heading(line) else { continue }
            if let match = line.firstMatch(of: #/^#{2,4}\s+P([0-3])-(\d+)[\s　:：]*(.*)$/#) {
                let body = section(lines, after: index, level: heading)
                findings.append(ReviewFinding(
                    id: "P\(match.1)-\(match.2)", severity: Int(match.1) ?? 3,
                    title: String(match.3).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "　：:"))),
                    body: body, locations: locations(in: body)))
            } else if summary == nil, heading == 2, line.contains("结论") || line.contains("总结") {
                let body = section(lines, after: index, level: heading)
                summary = body.isEmpty ? nil : body
            }
        }
        return (summary, findings)
    }


    /// Its level, for a Markdown heading.
    private static func heading(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    /// The lines after a heading, up to one of the same or a higher level, or a rule.
    private static func section(_ lines: [String], after index: Int, level: Int) -> String {
        var body: [String] = []
        for line in lines[(index + 1)...] {
            if let next = heading(line), next <= level { break }
            if ["---", "***", "___"].contains(line.trimmingCharacters(in: .whitespaces)) { break }
            body.append(line)
        }
        return body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The code spans of the 位置 line and the list under it, up to the next label or a
    /// blank line.
    static func locations(in body: String) -> [CodeLocation] {
        let lines = body.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.contains("位置") }) else { return [] }
        var text = lines[start]
        for line in lines[(start + 1)...] {
            if line.trimmingCharacters(in: .whitespaces).isEmpty || line.contains("**") { break }
            text += "\n" + line
        }
        return text.matches(of: #/`([A-Za-z0-9_.\/-]+\.[A-Za-z0-9]+):(\d+)(?:-(\d+))?`/#).compactMap { match in
            guard let first = Int(match.2) else { return nil }
            return CodeLocation(path: String(match.1), start: first, end: match.3.flatMap { Int($0) } ?? first)
        }
    }
}

/// One file of an MR's diff, with the lines a comment can sit on.
public struct DiffFile: Sendable, Equatable {
    public let newPath: String
    public let oldPath: String
    /// Each new-side line shown in the diff: the old line it was, or nil when added.
    public let lines: [Int: Int?]

    public init(newPath: String, oldPath: String, diff: String) {
        self.newPath = newPath
        self.oldPath = oldPath
        lines = Self.lines(in: diff)
    }

    static func lines(in diff: String) -> [Int: Int?] {
        var lines: [Int: Int?] = [:]
        var old = 0
        var new = 0
        for line in diff.components(separatedBy: "\n") {
            if let hunk = line.firstMatch(of: #/^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/#) {
                old = Int(hunk.1) ?? 0
                new = Int(hunk.2) ?? 0
                continue
            }
            guard new > 0, let mark = line.first else { continue }
            switch mark {
            case "+":
                lines[new] = .some(nil)
                new += 1
            case "-":
                old += 1
            case " ":
                lines[new] = old
                new += 1
                old += 1
            default:
                break
            }
        }
        return lines
    }
}

/// Where a line comment sits in an MR's diff.
public struct DiffPosition: Sendable, Equatable {
    public let newPath: String
    public let oldPath: String
    public let newLine: Int
    /// Set for a line the change left as it was.
    public let oldLine: Int?
}

public enum DiffAnchor {
    /// The first of a finding's locations that lands in the diff, on an added line of
    /// its range when it has one, else on any shown line of it.
    public static func position(for locations: [CodeLocation], in files: [DiffFile]) -> DiffPosition? {
        for location in locations {
            guard let file = file(location.path, in: files) else { continue }
            let range = location.start...location.end
            let shown = range.filter { file.lines[$0] != nil }
            guard let line = shown.first(where: { file.lines[$0] == .some(nil) }) ?? shown.first else { continue }
            return DiffPosition(newPath: file.newPath, oldPath: file.oldPath, newLine: line, oldLine: file.lines[line] ?? nil)
        }
        return nil
    }

    /// The file a report's path names: the same path, else the one file ending in it.
    static func file(_ path: String, in files: [DiffFile]) -> DiffFile? {
        if let exact = files.first(where: { $0.newPath == path }) { return exact }
        let ending = files.filter { $0.newPath.hasSuffix("/" + path) }
        return ending.count == 1 ? ending.first : nil
    }
}
