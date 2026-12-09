import Foundation

/// The checkout a session works in when its agent moved there without moving the session.
/// An agent that runs `git worktree add` and `cd`s into the new worktree keeps its process
/// in the launch folder, so `claude agents` still names that folder; only the transcript
/// shows where the work went.
///
/// The transcript's lines are followed oldest first:
/// - a line whose `cwd` changed from the line before and is in another checkout of the same
///   repository moves the session there. A `cwd` back in the launch checkout moves nothing:
///   the shell returns there by itself whenever a command leaves the project. One that did
///   not change moves nothing either, so a file written elsewhere since still counts.
/// - a file written with an edit tool moves the session to that file's checkout, the launch
///   checkout included.
/// - a `worktree-state` line, written when Claude Code itself moves the session into or out
///   of a worktree (`claude --worktree`, EnterWorktree, ExitWorktree), drops what came
///   before: the launch folder `claude agents` lists has moved with it.
///
/// Folders outside the repository, and the checkouts AgentBell makes for reviews and
/// reports, are not evidence. Sessions launched in one of those are not followed.
public enum WorkCheckout {
    public struct Scan: Sendable, Equatable {
        /// The checkout's top folder; nil for the launch checkout.
        public var checkout: String?
        /// The `cwd` of the last line followed.
        public var cwd: String?
        /// Bytes of the transcript followed so far, up to the end of its last whole line.
        public var offset: UInt64

        public init(checkout: String? = nil, cwd: String? = nil, offset: UInt64 = 0) {
            self.checkout = checkout
            self.cwd = cwd
            self.offset = offset
        }
    }

    static let editTools: Set = ["Write", "Edit", "MultiEdit", "NotebookEdit"]
    private static let cwdKey = Data(#""cwd":""#.utf8)
    private static let stateKey = Data(#""worktree-state""#.utf8)

    /// Follows what was added to the transcript since `previous`, or the whole file without
    /// one. A file now shorter than what was followed is followed again from the start.
    public static func scan(_ url: URL, launch: ProjectInfo, after previous: Scan?) -> Scan? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
              let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }
        let start = previous.flatMap { $0.offset <= size.uint64Value ? $0 : nil } ?? Scan()
        try? handle.seek(toOffset: start.offset)
        let data = (try? handle.readToEnd()) ?? Data()
        // A line still being written is followed on the next scan, once it is whole.
        guard let end = data.lastIndex(of: 0x0A) else { return start }
        let lines = data[data.startIndex...end]
        var next = follow(lines, launch: launch, from: start)
        next.offset = start.offset + UInt64(lines.count)
        return next
    }

    /// Where `lines` leave the session, starting from `scan`. The offset is left as it was.
    static func follow(_ lines: Data, launch: ProjectInfo, from scan: Scan) -> Scan {
        // Outside a repository there is no other checkout to move to; a review or a report
        // stays where AgentBell put it.
        guard launch.branch != nil, launch.review == nil, launch.weekly == nil else {
            return Scan(offset: scan.offset)
        }
        let home = launch.worktree ?? launch.root
        var places: [String: String?] = [:]
        // The checkout holding `folder`: its top folder, or nil when it is not evidence.
        func place(_ folder: String) -> String? {
            if let known = places[folder] { return known }
            let info = ProjectInfo.lookup(cwd: folder)
            let found = info.root == launch.root && info.review == nil && info.weekly == nil
                ? info.worktree ?? info.root : nil
            places[folder] = found
            return found
        }

        var next = scan
        for line in lines.split(separator: 0x0A) {
            let hasCwd = line.range(of: cwdKey) != nil
            let hasState = line.range(of: stateKey) != nil
            guard hasCwd || hasState,
                  let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
            else { continue }
            if object["type"] as? String == "worktree-state" {
                next.checkout = nil
                continue
            }
            if let cwd = object["cwd"] as? String, cwd != next.cwd {
                next.cwd = cwd
                if let found = place(cwd), found != home { next.checkout = found }
            }
            for path in editedFiles(object) {
                guard let found = place((path as NSString).deletingLastPathComponent) else { continue }
                next.checkout = found == home ? nil : found
            }
        }
        return next
    }

    /// The files an assistant line writes with edit tools, in order.
    private static func editedFiles(_ object: [String: Any]) -> [String] {
        guard object["type"] as? String == "assistant",
              let message = object["message"] as? [String: Any],
              let content = message["content"] as? [[String: Any]]
        else { return [] }
        return content.compactMap { block in
            guard block["type"] as? String == "tool_use",
                  let name = block["name"] as? String, editTools.contains(name),
                  let input = block["input"] as? [String: Any],
                  let path = (input["file_path"] ?? input["notebook_path"]) as? String,
                  path.hasPrefix("/")
            else { return nil }
            return path
        }
    }
}
