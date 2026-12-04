import Foundation

/// An issue's Markdown file, `issues/03 登录超时.md`. What the app keeps track of sits in
/// the properties at the top, which Obsidian shows as properties; the rest is plain text.
///
///     ---
///     source: bug
///     repo: robot-web
///     status: dropped
///     created: 2026-11-29T02:00:00Z
///     closed: 2026-11-30T08:00:00Z
///     reason: "不复现"
///     ---
///
///     # 登录超时
///
///     复现步骤……
///
///     ## 链接
///
///     - https://jira.example.com/browse/APP-12
///
///     ## 附件
///
///     - ![03-截图.png](03-截图.png)
public enum IssueDocument {
    static let resolutionHeading = "## 怎么解决的"
    static let linksHeading = "## 链接"
    static let attachmentsHeading = "## 附件"
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp"]

    public static func render(_ issue: TaskIssue) -> String {
        var properties = [
            "source: \(issue.source.rawValue)",
        ]
        if let repository = issue.repository { properties.append("repo: \(quoted(repository))") }
        properties += [
            "status: \(issue.status.rawValue)",
            "created: \(dateString(issue.createdAt))",
        ]
        if let closed = issue.closedAt { properties.append("closed: \(dateString(closed))") }
        if issue.status == .dropped { properties.append("reason: \(quoted(issue.reason))") }
        if !issue.sessionIDs.isEmpty { properties.append("sessions: [\(issue.sessionIDs.joined(separator: ", "))]") }
        properties += issue.extraProperties

        var blocks = ["---\n" + properties.joined(separator: "\n") + "\n---",
                      "# " + issue.title.replacingOccurrences(of: "\n", with: " ")]
        if !issue.detail.isEmpty { blocks.append(issue.detail) }
        if !issue.resolution.isEmpty {
            blocks.append(resolutionHeading)
            blocks.append(issue.resolution)
        }
        if !issue.links.isEmpty {
            blocks.append(linksHeading)
            blocks.append(issue.links.map { "- \($0)" }.joined(separator: "\n"))
        }
        if !issue.attachments.isEmpty {
            blocks.append(attachmentsHeading)
            blocks.append(issue.attachments.map { "- " + attachmentLink($0) }.joined(separator: "\n"))
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// Lenient, since the file may have been edited by hand. Text in no known place goes
    /// to the detail, so nothing written there is dropped.
    static func parse(_ text: String, number: Int) -> TaskIssue {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var properties: [String: String] = [:]
        var extra: [String] = []
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            for line in lines[1..<end] {
                if let (key, value) = property(line), knownKeys.contains(key) {
                    properties[key] = value
                } else {
                    extra.append(line)
                }
            }
            lines.removeSubrange(0...end)
        }

        var title = ""
        if let index = lines.firstIndex(where: { $0.hasPrefix("# ") }) {
            title = String(lines[index].dropFirst(2)).trimmingCharacters(in: .whitespaces)
            lines.remove(at: index)
        }
        let resolution = takeSection(resolutionHeading, from: &lines).joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let links = takeSection(linksHeading, from: &lines).compactMap(listItem)
        let attachments = takeSection(attachmentsHeading, from: &lines).compactMap(linkTarget)
        let detail = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

        let status = properties["status"].flatMap(TaskIssue.Status.init) ?? .open
        return TaskIssue(
            number: number,
            title: title,
            detail: detail,
            source: properties["source"].flatMap(TaskIssue.Source.init) ?? .other,
            status: status,
            reason: status == .dropped ? properties["reason"] ?? "" : "",
            links: links,
            attachments: attachments,
            resolution: resolution,
            sessionIDs: properties["sessions"].map(list) ?? [],
            createdAt: properties["created"].flatMap(date) ?? Date(timeIntervalSince1970: 0),
            closedAt: status == .open ? nil : properties["closed"].flatMap(date),
            extraProperties: extra,
            repository: properties["repo"].flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    public static func isImage(_ name: String) -> Bool {
        imageExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    // MARK: - Pieces

    private static let knownKeys: Set<String> = ["source", "repo", "status", "created", "closed", "reason", "sessions"]

    /// `[a, b]` as written here, or `a, b`.
    static func list(_ value: String) -> [String] {
        value.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }
            .filter { !$0.isEmpty }
    }

    static func property(_ line: String) -> (String, String)? {
        guard !line.hasPrefix(" "), let colon = line.firstIndex(of: ":") else { return nil }
        let key = line[..<colon].trimmingCharacters(in: .whitespaces)
        let raw = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return (key, unquoted(raw))
    }

    /// A double-quoted value as JSON writes it, which YAML reads the same way.
    static func quoted(_ value: String) -> String {
        let single = value.replacingOccurrences(of: "\n", with: " ")
        guard let data = try? JSONEncoder().encode(single), let text = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return text
    }

    private static func unquoted(_ value: String) -> String {
        if value.hasPrefix("\""), let decoded = try? JSONDecoder().decode(String.self, from: Data(value.utf8)) {
            return decoded
        }
        if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") {
            return String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return value
    }

    /// Removes the `## ` section and returns its lines.
    private static func takeSection(_ heading: String, from lines: inout [String]) -> [String] {
        guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == heading }) else {
            return []
        }
        let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("## ") } ?? lines.endIndex
        let body = Array(lines[(start + 1)..<end])
        lines.removeSubrange(start..<end)
        return body
    }

    private static func listItem(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") else { return nil }
        let item = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
        return item.isEmpty ? nil : item
    }

    /// The target of the first `[…](target)` or `![…](target)` on the line.
    private static func linkTarget(_ line: String) -> String? {
        guard let open = line.range(of: "]("),
              let close = line[open.upperBound...].lastIndex(of: ")") else { return nil }
        var target = String(line[open.upperBound..<close])
        if target.hasPrefix("<") && target.hasSuffix(">") { target = String(target.dropFirst().dropLast()) }
        let name = target.removingPercentEncoding ?? target
        return name.isEmpty ? nil : name
    }

    private static func attachmentLink(_ name: String) -> String {
        let target = name.contains(" ") || name.contains(")") ? "<\(name)>" : name
        return (isImage(name) ? "!" : "") + "[\(name)](\(target))"
    }

    static func dateString(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    static func date(_ text: String) -> Date? {
        ISO8601DateFormatter().date(from: text)
    }
}
