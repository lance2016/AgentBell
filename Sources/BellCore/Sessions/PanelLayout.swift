import Foundation

public struct SessionGroup: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let sessions: [Session]
}

/// A project as the sidebar lists it: its open sessions, and the ones closed lately.
public struct ProjectEntry: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let live: [Session]
    /// Most recently ended first.
    public let closed: [Session]

    public init(id: String, name: String, live: [Session], closed: [Session]) {
        self.id = id
        self.name = name
        self.live = live
        self.closed = closed
    }
}

/// What the menu bar icon shows.
public enum OverallStatus: Sendable, Equatable {
    case idle
    case working
    case waiting(count: Int)
    case failed
}

/// Where a click on the desktop mascot goes: the session behind what it shows.
public enum MascotClick: Sendable, Equatable {
    /// Back to that session's terminal, as a click on its bubble does.
    case jump(String)
    /// The session window, on that session.
    case show(String)
    /// Nothing in particular: the window opens, or closes when it is in front.
    case toggle
}

public enum PanelLayout {
    /// Groups live sessions by project. Waiting comes first, followed by failures,
    /// working sessions, and the rest. Waiting rows are oldest first. Other rows and
    /// projects use recent activity, so tool calls never move busy rows under the cursor.
    public static func groups(_ sessions: [Session], pinned: [String] = []) -> [SessionGroup] {
        let byRoot = Dictionary(grouping: listed(sessions), by: \.project.root)
        let groups = byRoot.map { root, members -> SessionGroup in
            let sorted = members.sorted(by: rowOrder)
            return SessionGroup(id: root, name: sorted[0].project.name, sessions: sorted)
        }
        return pinnedFirst(groups.sorted(by: groupOrder), pinned: pinned)
    }

    /// The sessions the project lists show. A weekly report's session is read from the
    /// 周报 page, so it is no project of its own; 待处理 and notifications still see it.
    public static func listed(_ sessions: [Session]) -> [Session] {
        sessions.filter { $0.project.weekly == nil }
    }

    /// Every project with an open session, in `groups` order, then those with only
    /// closed sessions, the most recently closed first.
    public static func projects(live: [Session], recent: [Session], pinned: [String] = []) -> [ProjectEntry] {
        let recent = listed(recent)
        let closedByRoot = Dictionary(grouping: recent, by: \.project.root)
        let open = groups(live).map { group in
            ProjectEntry(
                id: group.id, name: group.name, live: group.sessions, closed: closedByRoot[group.id] ?? []
            )
        }
        let openRoots = Set(open.map(\.id))
        var closedOnly: [ProjectEntry] = []
        for session in recent where !openRoots.contains(session.project.root) {
            guard !closedOnly.contains(where: { $0.id == session.project.root }) else { continue }
            let closed = closedByRoot[session.project.root] ?? []
            closedOnly.append(ProjectEntry(
                id: session.project.root, name: session.project.name, live: [], closed: closed
            ))
        }
        return pinnedFirst(open + closedOnly, pinned: pinned)
    }

    /// The project the sidebar opens on: the topmost pinned one that is listed, else the
    /// one looked at last, else the first. Someone waiting elsewhere shows on its lamp and
    /// on 待处理; a bubble or notification goes to its session instead.
    public static func openingProject(_ projects: [ProjectEntry], pinned: [String], last: String?) -> String? {
        let listed = Set(projects.map(\.id))
        if let topPinned = pinned.first(where: listed.contains) { return topPinned }
        if let last, listed.contains(last) { return last }
        return projects.first?.id
    }

    private static func pinnedFirst<Project: Identifiable>(
        _ projects: [Project], pinned: [String]
    ) -> [Project] where Project.ID == String {
        guard !pinned.isEmpty else { return projects }
        var byID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        let first = pinned.compactMap { byID.removeValue(forKey: $0) }
        return first + projects.filter { byID[$0.id] != nil }
    }

    public static func attentionOrder(_ sessions: [Session]) -> [Session] {
        sessions.sorted(by: rowOrder)
    }

    /// Where the jump shortcut goes: the session waiting longest, else the latest failure.
    public static func nextAttention(_ sessions: [Session]) -> Session? {
        attentionOrder(sessions.filter { !$0.isEnded && ($0.state == .waiting || $0.state == .failed) }).first
    }

    /// Follows the mascot's look: 等你 or 出错 goes to `nextAttention`, 完成 to the round
    /// that finished last, 工作中 opens the window on the session busy most recently.
    public static func mascotClick(_ sessions: [Session], celebrating: Bool) -> MascotClick {
        if let session = nextAttention(sessions) { return .jump(session.id) }
        let open = sessions.filter { !$0.isEnded }
        if celebrating, let done = latest(open.filter { $0.state == .completed }) { return .jump(done.id) }
        if let busy = latest(open.filter { $0.state == .working || $0.state == .background }) { return .show(busy.id) }
        return .toggle
    }

    private static func latest(_ sessions: [Session]) -> Session? {
        sessions.max { $0.stateSince < $1.stateSince }
    }

    public static func overallStatus(_ sessions: [Session]) -> OverallStatus {
        let waiting = sessions.filter { $0.state == .waiting }.count
        if waiting > 0 { return .waiting(count: waiting) }
        if sessions.contains(where: { $0.state == .failed }) { return .failed }
        if sessions.contains(where: { $0.state == .working || $0.state == .background }) { return .working }
        return .idle
    }

    private static func groupRank(_ group: SessionGroup) -> Int {
        let states = Set(group.sessions.map(\.state))
        if states.contains(.waiting) { return 0 }
        if states.contains(.failed) { return 1 }
        // Finished and not yet looked at: something to read, before work that needs nothing.
        if states.contains(.completed) { return 2 }
        if states.contains(.working) || states.contains(.background) { return 3 }
        return 4
    }

    private static func groupOrder(_ lhs: SessionGroup, _ rhs: SessionGroup) -> Bool {
        let (lr, rr) = (groupRank(lhs), groupRank(rhs))
        if lr != rr { return lr < rr }
        let (la, ra) = (latestActivity(lhs), latestActivity(rhs))
        if la != ra { return la > ra }
        return lhs.id < rhs.id
    }

    private static func latestActivity(_ group: SessionGroup) -> Date {
        group.sessions.map(Copy.since).max() ?? .distantPast
    }

    private static func rowRank(_ session: Session) -> Int {
        switch session.state {
        case .waiting: return 0
        case .failed: return 1
        case .completed: return 2
        case .working, .background: return 3
        default: return 4
        }
    }

    private static func rowOrder(_ lhs: Session, _ rhs: Session) -> Bool {
        let (lr, rr) = (rowRank(lhs), rowRank(rhs))
        if lr != rr { return lr < rr }
        let (ls, rs) = (Copy.since(lhs), Copy.since(rhs))
        if ls != rs { return lr == 0 ? ls < rs : ls > rs }
        return lhs.id < rhs.id
    }
}
