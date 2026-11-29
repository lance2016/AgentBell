import Foundation

/// Issues live in the task's `issues/` folder: `03 登录超时.md`, with its attachments
/// beside it as `03-截图.png`. The number at the front is the issue's identity, so a file
/// renamed by hand keeps it as long as the number stays.
extension TaskArchive {
    static let issuesFolderName = "issues"

    public static func issuesFolder(in taskFolder: URL) -> URL {
        taskFolder.appendingPathComponent(issuesFolderName, isDirectory: true)
    }

    /// Markdown files without a number in front are not issues and are left alone.
    func readIssues(in folder: URL) -> (issues: [TaskIssue], files: [String: String]) {
        let directory = Self.issuesFolder(in: folder)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var issues: [TaskIssue] = []
        var files: [String: String] = [:]
        var numbers: Set<Int> = []
        for name in names.sorted() where name.hasSuffix(".md") {
            guard let number = Self.issueNumber(name), numbers.insert(number).inserted,
                  let text = try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
            else { continue }
            issues.append(IssueDocument.parse(text, number: number))
            files[name] = text
        }
        return (issues.sorted { $0.number < $1.number }, files)
    }

    /// Writes what changed. A file still named after the old title follows a new title;
    /// an issue no longer on the task is discarded with its attachments.
    func writeIssues(_ issues: [TaskIssue], in folder: URL, previous: StoredTask?) throws -> [String: String] {
        let directory = Self.issuesFolder(in: folder)
        let previousFiles = previous?.issueFiles ?? [:]
        var previousNames: [Int: String] = [:]
        for name in previousFiles.keys.sorted() {
            if let number = Self.issueNumber(name), previousNames[number] == nil { previousNames[number] = name }
        }
        let previousIssues = Dictionary((previous?.task.issues ?? []).map { ($0.number, $0) }) { first, _ in first }
        if !issues.isEmpty {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        var files: [String: String] = [:]
        for issue in issues {
            let text = IssueDocument.render(issue)
            var name = previousNames[issue.number]
            let before = name.flatMap { previousFiles[$0] }
            if let current = name, let old = previousIssues[issue.number], old.title != issue.title,
               Self.isGenerated(String(current.dropLast(3)), base: Self.issueBase(old)) {
                name = try moveToFreeName(directory.appendingPathComponent(current), base: Self.issueBase(issue),
                                          ext: ".md", in: directory).lastPathComponent
            }
            let fileName = try name ?? freeName(base: Self.issueBase(issue), ext: ".md", in: directory)
            let url = directory.appendingPathComponent(fileName)
            if before != text || !FileManager.default.fileExists(atPath: url.path) {
                try Data(text.utf8).write(to: url, options: .atomic)
            }
            files[fileName] = text
        }

        let kept = Set(issues.map(\.number))
        for (number, name) in previousNames where !kept.contains(number) {
            try discard(directory.appendingPathComponent(name))
            for attachment in previousIssues[number]?.attachments ?? [] {
                try? discard(directory.appendingPathComponent(attachment))
            }
        }
        return files
    }

    // MARK: - Attachments

    /// Copies the file beside the issue's Markdown and returns the name it got there.
    public func attach(file: URL, toIssue number: Int, in folder: URL) throws -> String {
        try attach(toIssue: number, original: file.lastPathComponent, in: folder) {
            try FileManager.default.copyItem(at: file, to: $0)
        }
    }

    /// Writes `data`, such as a pasted screenshot, beside the issue's Markdown.
    public func attach(data: Data, named original: String, toIssue number: Int, in folder: URL) throws -> String {
        try attach(toIssue: number, original: original, in: folder) {
            try data.write(to: $0, options: .withoutOverwriting)
        }
    }

    public func discardAttachment(_ name: String, in folder: URL) throws {
        let url = Self.issuesFolder(in: folder).appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try discard(url)
    }

    private func attach(toIssue number: Int, original: String, in folder: URL,
                        write: (URL) throws -> Void) throws -> String {
        let directory = Self.issuesFolder(in: folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ext = (original as NSString).pathExtension
        let stem = Self.safeName((original as NSString).deletingPathExtension, empty: "附件")
            .replacingOccurrences(of: " ", with: "-")
        let base = "\(Self.paddedNumber(number))-\(stem)"
        for name in Self.candidates(base, ext: ext.isEmpty ? "" : ".\(ext)") {
            let target = directory.appendingPathComponent(name.replacingOccurrences(of: " ", with: "-"))
            guard !FileManager.default.fileExists(atPath: target.path) else { continue }
            do {
                try write(target)
                return target.lastPathComponent
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw TaskArchiveError.noFreeName(base)
    }

    // MARK: - Names

    static func issueNumber(_ name: String) -> Int? {
        Int(name.prefix { $0.isASCII && $0.isNumber })
    }

    static func paddedNumber(_ number: Int) -> String {
        number < 10 ? "0\(number)" : "\(number)"
    }

    /// `03 登录超时`, without `.md`.
    static func issueBase(_ issue: TaskIssue) -> String {
        "\(paddedNumber(issue.number)) \(safeName(issue.title, empty: "未命名问题"))"
    }

    private func freeName(base: String, ext: String, in directory: URL) throws -> String {
        for name in Self.candidates(base, ext: ext)
        where !FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) {
            return name
        }
        throw TaskArchiveError.noFreeName(base)
    }
}
