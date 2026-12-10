import Foundation

/// Reads a session file into counts. Prompts and replies are looked at only to tell what
/// kind of line each is; nothing of their text is kept.
public enum SessionTallyReader {
    // MARK: Claude Code

    private static let userMark = Array(#""type":"user""#.utf8)
    private static let assistantMark = Array(#""type":"assistant""#.utf8)

    public static func claude(_ url: URL, calendar: Calendar = StatsDay.calendar) -> SessionTally? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return claude(data, calendar: calendar)
    }

    /// A prompt starts a stretch of work; every later line of the session, up to the
    /// next prompt, extends it unless the gap is too long to be one stretch.
    static func claude(_ data: Data, calendar: Calendar) -> SessionTally {
        var tally = SessionTally()
        var lastAt: Date?
        // One reply is written as several lines, each carrying the reply's whole usage.
        var countedMessages: Set<String> = []
        forEachLine(data, where: { has($0, userMark) || has($0, assistantMark) }) { object in
            guard let type = object["type"] as? String, type == "user" || type == "assistant",
                  let at = date(object["timestamp"])
            else { return }
            if tally.cwd == nil, let cwd = object["cwd"] as? String, !cwd.isEmpty { tally.cwd = cwd }
            let sidechain = object["isSidechain"] as? Bool == true
            if type == "user", !sidechain, Transcript.typedPrompt(object) != nil {
                tally.countPrompt(at: at, calendar: calendar)
                tally.markBusy(from: at, to: at, calendar: calendar)
                lastAt = at
                return
            }
            if type == "assistant", let message = object["message"] as? [String: Any],
               let usage = message["usage"] as? [String: Any],
               countedMessages.insert(message["id"] as? String ?? UUID().uuidString).inserted {
                let fresh = int(usage["input_tokens"])
                let written = int(usage["cache_creation_input_tokens"])
                let read = int(usage["cache_read_input_tokens"])
                tally.addTokens(input: fresh + written + read, cached: read, output: int(usage["output_tokens"]),
                                at: at, calendar: calendar)
            }
            extend(&tally, from: &lastAt, to: at, calendar: calendar)
        }
        return tally
    }

    // MARK: Codex

    public static func codex(_ url: URL, calendar: Calendar = StatsDay.calendar) -> SessionTally? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return codex(data, calendar: calendar)
    }

    /// Turns the user or `codex exec` started are prompts. Tokens come from the running
    /// total each `token_count` reports, so a repeated report adds nothing.
    static func codex(_ data: Data, calendar: Calendar) -> SessionTally {
        var tally = SessionTally()
        var lastAt: Date?
        var total = (input: 0, cached: 0, output: 0)
        forEachLine(data, where: { _ in true }) { object in
            guard let at = date(object["timestamp"]), let payload = object["payload"] as? [String: Any] else { return }
            let type = object["type"] as? String
            if type == "session_meta", tally.cwd == nil, let cwd = payload["cwd"] as? String, !cwd.isEmpty {
                tally.cwd = cwd
            }
            guard type == "event_msg" else {
                extend(&tally, from: &lastAt, to: at, calendar: calendar)
                return
            }
            switch payload["type"] as? String {
            case "task_started":
                let trigger = (payload["turn_attribution"] as? [String: Any])?["turn_trigger"] as? String
                if trigger == nil || trigger == "user" || trigger == "exec" {
                    tally.countPrompt(at: at, calendar: calendar)
                    tally.markBusy(from: at, to: at, calendar: calendar)
                    lastAt = at
                    return
                }
            case "token_count":
                if let usage = ((payload["info"] as? [String: Any])?["total_token_usage"]) as? [String: Any] {
                    let now = (input: int(usage["input_tokens"]), cached: int(usage["cached_input_tokens"]),
                               output: int(usage["output_tokens"]))
                    tally.addTokens(input: max(0, now.input - total.input), cached: max(0, now.cached - total.cached),
                                    output: max(0, now.output - total.output), at: at, calendar: calendar)
                    total = (max(now.input, total.input), max(now.cached, total.cached), max(now.output, total.output))
                }
            default:
                break
            }
            extend(&tally, from: &lastAt, to: at, calendar: calendar)
        }
        return tally
    }

    // MARK: Lines

    private static func extend(_ tally: inout SessionTally, from lastAt: inout Date?, to at: Date, calendar: Calendar) {
        if let last = lastAt, at >= last, at.timeIntervalSince(last) <= SessionTally.maxGap {
            tally.markBusy(from: last, to: at, calendar: calendar)
        } else {
            // Long after the last line, such as background work waking the session: a
            // new stretch, not the time between.
            tally.markBusy(from: at, to: at, calendar: calendar)
        }
        lastAt = at
    }

    /// Decodes the lines `filter` lets through, cheaply tested on the raw bytes first.
    private static func forEachLine(_ data: Data, where filter: (UnsafeRawBufferPointer) -> Bool,
                                    _ body: ([String: Any]) -> Void) {
        data.withUnsafeBytes { (file: UnsafeRawBufferPointer) in
            guard let base = file.baseAddress else { return }
            var offset = 0
            while offset < file.count {
                let start = base + offset
                let rest = file.count - offset
                let length = memchr(start, 0x0A, rest).map { start.distance(to: UnsafeRawPointer($0)) } ?? rest
                offset += length + 1
                let line = UnsafeRawBufferPointer(start: start, count: length)
                guard length > 0, filter(line),
                      let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any]
                else { continue }
                body(object)
            }
        }
    }

    private static func has(_ line: UnsafeRawBufferPointer, _ mark: [UInt8]) -> Bool {
        memmem(line.baseAddress, line.count, mark, mark.count) != nil
    }

    private static func date(_ value: Any?) -> Date? {
        (value as? String).flatMap(ISO8601DateFormatter.withFraction.date(from:))
    }

    private static func int(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? 0
    }
}
