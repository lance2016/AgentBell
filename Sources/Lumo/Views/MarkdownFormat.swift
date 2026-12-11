import Foundation

/// What a format button of the note editor does to the Markdown source: marks around the
/// selection, or a marker before each line it touches. Pressed again on its own result,
/// it takes the marks away.
enum MarkdownStyle: CaseIterable {
    case heading, bold, italic, code, link, bulletList, numberedList, quote
}

/// One replacement in the source, in UTF-16 offsets as `NSTextView` counts them.
struct MarkdownEdit: Equatable {
    let range: NSRange
    let replacement: String
    /// What is selected once the replacement is in.
    let selection: NSRange
}

extension MarkdownStyle {
    func edit(_ text: String, selection: NSRange) -> MarkdownEdit {
        let source = text as NSString
        switch self {
        case .bold: return Self.wrap(source, selection, mark: "**")
        case .italic: return Self.wrap(source, selection, mark: "*")
        case .code:
            let picked = source.substring(with: selection)
            guard picked.contains("\n") else { return Self.wrap(source, selection, mark: "`") }
            let replacement = "```\n" + picked + "\n```"
            return MarkdownEdit(range: selection, replacement: replacement,
                                selection: NSRange(location: selection.location + 4, length: selection.length))
        case .link: return Self.link(source, selection)
        case .heading, .bulletList, .numberedList, .quote: return prefixLines(source, selection)
        }
    }

    /// `mark` on both sides; already on both sides of the selection, taken away.
    private static func wrap(_ source: NSString, _ selection: NSRange, mark: String) -> MarkdownEdit {
        let width = (mark as NSString).length
        let before = NSRange(location: selection.location - width, length: width)
        let after = NSRange(location: NSMaxRange(selection), length: width)
        if before.location >= 0, NSMaxRange(after) <= source.length,
           source.substring(with: before) == mark, source.substring(with: after) == mark {
            return MarkdownEdit(range: NSRange(location: before.location, length: selection.length + 2 * width),
                                replacement: source.substring(with: selection),
                                selection: NSRange(location: before.location, length: selection.length))
        }
        return MarkdownEdit(range: selection, replacement: mark + source.substring(with: selection) + mark,
                            selection: NSRange(location: selection.location + width, length: selection.length))
    }

    /// `[name](address)`: the selection is the name, or the address when it is one; the
    /// cursor goes where the other is to be typed.
    private static func link(_ source: NSString, _ selection: NSRange) -> MarkdownEdit {
        let picked = source.substring(with: selection)
        if picked.hasPrefix("http://") || picked.hasPrefix("https://") {
            return MarkdownEdit(range: selection, replacement: "[](\(picked))",
                                selection: NSRange(location: selection.location + 1, length: 0))
        }
        let replacement = "[\(picked)]()"
        return MarkdownEdit(range: selection, replacement: replacement,
                            selection: NSRange(location: selection.location + (replacement as NSString).length - 1,
                                               length: 0))
    }

    /// The marker before every line the selection touches; when all of them have it,
    /// taken off instead. A heading replaces another level.
    private func prefixLines(_ source: NSString, _ selection: NSRange) -> MarkdownEdit {
        // A selection that ends at the start of a line does not reach into it.
        var touched = selection
        if touched.length > 0, source.character(at: NSMaxRange(touched) - 1) == 0x0A { touched.length -= 1 }
        var range = source.lineRange(for: touched)
        if range.length > 0, source.character(at: NSMaxRange(range) - 1) == 0x0A { range.length -= 1 }
        let lines = source.substring(with: range).components(separatedBy: "\n")
        let removing = lines.allSatisfy { existingPrefix(of: $0) != nil }
        let changed = lines.enumerated().map { index, line in
            let bare = existingPrefix(of: line).map { String(line.dropFirst($0.count)) } ?? line
            if removing { return bare }
            return marker(at: index) + (self == .heading ? Self.droppingHeading(line) : line)
        }
        let replacement = changed.joined(separator: "\n")
        let newLength = (replacement as NSString).length
        guard selection.length == 0 else {
            return MarkdownEdit(range: range, replacement: replacement,
                                selection: NSRange(location: range.location, length: newLength))
        }
        let cursor = max(range.location, selection.location + newLength - range.length)
        return MarkdownEdit(range: range, replacement: replacement, selection: NSRange(location: cursor, length: 0))
    }

    private func marker(at index: Int) -> String {
        switch self {
        case .heading: "## "
        case .bulletList: "- "
        case .numberedList: "\(index + 1). "
        case .quote: "> "
        case .bold, .italic, .code, .link: ""
        }
    }

    /// This style's marker at the start of the line, as written there.
    private func existingPrefix(of line: String) -> String? {
        switch self {
        case .heading: return line.hasPrefix("## ") ? "## " : nil
        case .bulletList: return line.hasPrefix("- ") ? "- " : nil
        case .quote: return line.hasPrefix("> ") ? "> " : nil
        case .numberedList:
            let digits = line.prefix(while: \.isASCII).prefix(while: \.isNumber)
            guard !digits.isEmpty, line.dropFirst(digits.count).hasPrefix(". ") else { return nil }
            return digits + ". "
        case .bold, .italic, .code, .link: return nil
        }
    }

    /// The line without a heading marker of any level.
    private static func droppingHeading(_ line: String) -> String {
        let hashes = line.prefix(while: { $0 == "#" })
        guard (1...6).contains(hashes.count), line.dropFirst(hashes.count).hasPrefix(" ") else { return line }
        return String(line.dropFirst(hashes.count + 1))
    }
}
