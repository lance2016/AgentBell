import Foundation

/// The short lines shown for a conversation: a session's title or question, and what a
/// reply said, cut from the full text. Hook events and transcripts both use them.
public enum ConversationText {
    public static let maxTitleChars = 80
    static let maxReplyChars = 160
    /// A heading this short is a section label ("结论", "Summary"), not news.
    static let maxLabelChars = 8

    /// The first meaningful line, without Markdown marks, pasted-content tags,
    /// `[Image #2]` placeholders or a closing period, cut to `limit`. Terminal output
    /// pasted in starts with the shell's banner and prompt, which say nothing.
    public static func firstLine(_ text: String, limit: Int) -> String? {
        let line = text.split(separator: "\n")
            .filter { !isShellChrome($0) }
            .map { String($0).replacingOccurrences(of: #"\[(Image|Pasted text) #\d+[^\]]*\]"#, with: "", options: .regularExpression) }
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#>-* ")) }
            .first { !$0.isEmpty && !$0.hasPrefix("<") }
        guard let line else { return nil }
        let plain = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        var joined = plain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let last = joined.last, "。.".contains(last) { joined.removeLast() }
        guard !joined.isEmpty else { return nil }
        return joined.count > limit ? String(joined.prefix(limit - 1)) + "…" : joined
    }

    /// A reply's first line, past a short section heading such as "## 结论", which
    /// says little; the line under it says what happened.
    public static func replyLine(_ text: String) -> String? {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        if let first = lines.first, first.hasPrefix("#"),
           first.trimmingCharacters(in: CharacterSet(charactersIn: "#* ")).count <= maxLabelChars,
           firstLine(lines.dropFirst().joined(separator: "\n"), limit: maxReplyChars) != nil {
            return leadLine(lines.dropFirst().joined(separator: "\n"))
        }
        return leadLine(text)
    }

    /// The first line; when it only leads in to what follows ("可以直接复制："), the next
    /// line is joined to it, past a code fence, since that line says what the reply is.
    private static func leadLine(_ text: String) -> String? {
        guard let line = firstLine(text, limit: maxReplyChars) else { return nil }
        guard let colon = line.last, "：:".contains(colon) else { return line }
        let lines = text.split(separator: "\n").map(String.init)
        guard let lead = lines.firstIndex(where: { firstLine($0, limit: maxReplyChars) == line }) else { return line }
        let rest = lines[(lead + 1)...].filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
        guard let next = firstLine(rest.joined(separator: "\n"), limit: maxReplyChars) else { return line }
        return clip(line + (colon == ":" ? " " : "") + next, maxReplyChars)
    }

    /// "Last login: Thu Dec 11 09:12:01 on ttys003", or a prompt such as
    /// "me@host project % git status" or "➜  project git:(main) ✗".
    static func isShellChrome(_ line: Substring) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("Last login: ") || line.hasPrefix("➜ ") { return true }
        return line.range(of: #"^[\w.-]+@[\w.-]+[ :][^\n]*?[%$#](\s|$)"#, options: .regularExpression) != nil
    }

    /// One line, at most `limit` characters.
    public static func clip(_ text: String, _ limit: Int) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }
}
