import Foundation

/// One thing LUMO needs from the user or from macOS before it works fully.
public enum SetupStep: String, CaseIterable, Codable, Sendable {
    /// The `claude` program is found: without it there are no sessions to list.
    case claude
    /// Claude Code's hooks point at LUMO: without them nothing tells LUMO a session waits.
    case hooks
    case notifications
    /// Automation of the terminal picked in Settings: jumps reach the tab, not only the app.
    case terminalControl
    /// Accessibility: the ring around the split a jump lands on.
    case accessibility

    /// Without these LUMO shows nothing useful, so a first install cannot finish without them.
    public var isRequired: Bool { self == .claude || self == .hooks }
}

/// Why the setup window may open on this launch.
public enum SetupLaunch: Equatable, Sendable {
    /// Never ran on this Mac, or a first setup that was left before it finished.
    case firstInstall
    /// A new version of a copy that ran before. `knowsBefore` is false when the last run
    /// kept no record of what was on, as before this window existed.
    case update(knowsBefore: Bool)
    /// The same version as last time, setup finished.
    case same
}

/// What the last launch left behind, in UserDefaults.
public struct SetupRecord: Equatable, Sendable {
    public var lastVersion: String?
    /// The first setup ended with 开始使用. Copies that ran before the setup window existed
    /// count as finished.
    public var finished: Bool
    /// What was on at the last launch; nil before the first record.
    public var done: Set<SetupStep>?

    public init(lastVersion: String?, finished: Bool, done: Set<SetupStep>?) {
        self.lastVersion = lastVersion
        self.finished = finished
        self.done = done
    }
}

public enum SetupPlan {
    /// - Parameter ranBefore: some earlier copy left data behind, from before setup records existed.
    public static func launch(_ record: SetupRecord, version: String, ranBefore: Bool) -> SetupLaunch {
        guard record.lastVersion != nil else {
            return ranBefore ? .update(knowsBefore: false) : .firstInstall
        }
        if !record.finished { return .firstInstall }
        return record.lastVersion == version ? .same : .update(knowsBefore: record.done != nil)
    }

    /// The steps the setup window lists on this launch, in order; nil when it stays shut.
    ///
    /// A first install lists every step. An update lists only what it may have broken: a
    /// step that was on before and is off now, as when macOS no longer recognises a new
    /// signature, plus a required step that is off. With no record of before, every step
    /// that is off is listed once. Steps whose state is not known yet (the terminal not
    /// running) are left out of an update.
    /// - Parameters:
    ///   - available: the steps that apply on this Mac (no terminal control without a terminal).
    ///   - known: the steps whose state could be read now.
    ///   - done: the steps that are on now.
    ///   - before: what was on at the last launch.
    public static func steps(for launch: SetupLaunch, available: Set<SetupStep>, known: Set<SetupStep>,
                             done: Set<SetupStep>, before: Set<SetupStep>?) -> [SetupStep]? {
        let listed: Set<SetupStep>
        switch launch {
        case .same:
            return nil
        case .firstInstall:
            listed = available
        case .update(let knowsBefore):
            let off = available.intersection(known).subtracting(done)
            let broken = knowsBefore ? off.intersection(before ?? []) : off
            listed = broken.union(off.filter(\.isRequired))
        }
        let ordered = SetupStep.allCases.filter(listed.contains)
        return ordered.isEmpty ? nil : ordered
    }

    /// The record of what is on, kept for the next update. A step that could not be read
    /// keeps what was recorded for it.
    public static func record(done: Set<SetupStep>, known: Set<SetupStep>, before: Set<SetupStep>?) -> Set<SetupStep> {
        (before ?? []).subtracting(known).union(done.intersection(known))
    }

    /// 开始使用 is enabled once no required step is left.
    public static func canFinish(_ steps: [SetupStep], done: Set<SetupStep>) -> Bool {
        steps.filter(\.isRequired).allSatisfy(done.contains)
    }
}
