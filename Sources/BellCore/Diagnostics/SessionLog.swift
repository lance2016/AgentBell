import BellSupport
import Foundation

/// What the log keeps of sessions: when one starts, changes state and ends, by the first
/// characters of its id. Not every hook event: a round makes dozens and says little.
/// Never the row's text, which can quote the reply.
public enum SessionLog {
    public static func changes(from before: [String: Session], to after: [String: Session]) -> [String] {
        Set(before.keys).union(after.keys).sorted().compactMap { id in
            let name = "session \(AppLog.short(id))"
            switch (before[id], after[id]) {
            case (nil, let new?):
                return "\(name) appeared (\(new.state.rawValue))"
            case (_?, nil):
                return "\(name) left the list"
            case (let old?, let new?) where !old.isEnded && new.isEnded:
                return "\(name) ended"
            case (let old?, let new?) where old.state != new.state:
                return "\(name) \(old.state.rawValue) → \(new.state.rawValue)"
            default:
                return nil
            }
        }
    }
}
