import BellCore
import Foundation
import Observation

/// The sessions Claude Code keeps on disk, for projects and sessions the live list has let
/// go of (`SessionHistory`). The folders are scanned when a panel opens, at most every half
/// minute; a session's title is read only once its page is asked for, and again only when
/// its file changed. All reading happens off the main thread.
@MainActor
@Observable
final class HistoryStore {
    /// By project root.
    private(set) var projects: [String: SessionHistory.Project] = [:]
    /// Sessions read so far, by id.
    private(set) var sessions: [String: Session] = [:]
    /// Files read that hold no conversation, with their modification time when read.
    private var empty: [String: Date] = [:]

    @ObservationIgnored private var scanning: Task<Void, Never>?
    @ObservationIgnored private var scannedAt: Date?
    private var reading: Set<String> = []
    /// Branches read by `branch(of:cwd:)`, by session id.
    private var branches: [String: String] = [:]
    @ObservationIgnored private var branchReads: Set<String> = []
    private static let rescanAfter: TimeInterval = 30

    func refresh() {
        guard scanning == nil else { return }
        if let scannedAt, Date().timeIntervalSince(scannedAt) < Self.rescanAfter { return }
        scanning = Task {
            let found = await Task.detached(priority: .utility) {
                SessionHistory.projects(SessionHistory.scan())
            }.value
            projects = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
            scannedAt = Date()
            scanning = nil
        }
    }

    /// A project's saved sessions not shown elsewhere, newest first; those known to hold
    /// nothing are left out.
    func entries(_ root: String, excluding shown: Set<String>) -> [SessionHistory.Entry] {
        (projects[root]?.entries ?? []).filter { !shown.contains($0.file.id) && !isEmpty($0) }
    }

    /// The entry's session once read and still current; nil while it is being read. A file
    /// written again after the scan reads newer than its entry, which still counts.
    func session(_ entry: SessionHistory.Entry) -> Session? {
        guard let session = sessions[entry.file.id], let read = session.transcript?.modifiedAt, read >= entry.file.modifiedAt
        else { return nil }
        return session
    }

    func isLoading(_ entries: [SessionHistory.Entry]) -> Bool {
        entries.contains { reading.contains($0.file.id) }
    }

    /// Reads the entries not read yet, or changed since.
    func load(_ entries: [SessionHistory.Entry]) {
        let missing = entries.filter {
            session($0) == nil && !isEmpty($0) && !reading.contains($0.file.id)
        }
        guard !missing.isEmpty else { return }
        reading.formUnion(missing.map(\.file.id))
        Task {
            let read = await Task.detached(priority: .userInitiated) {
                missing.map { ($0, SessionHistory.session($0)) }
            }.value
            for (entry, session) in read {
                reading.remove(entry.file.id)
                if let session {
                    sessions[entry.file.id] = session
                } else {
                    empty[entry.file.id] = entry.file.modifiedAt
                }
            }
        }
    }

    /// The branch a session last worked on, for one known only from its file: a task's
    /// long-closed session, or one saved before sessions kept their branch. Read once in
    /// the background; nil until then.
    func branch(of id: String, cwd: String) -> String? {
        if let known = branches[id] { return known }
        if branchReads.insert(id).inserted {
            Task {
                let branch = await Self.readBranch(of: id, cwd: cwd)
                if let branch { branches[id] = branch }
            }
        }
        return nil
    }

    nonisolated static func readBranch(of id: String, cwd: String) async -> String? {
        await Task.detached(priority: .utility) {
            Transcript.locate(sessionID: id, cwd: cwd).flatMap(Transcript.read)?.branch
        }.value
    }

    private func isEmpty(_ entry: SessionHistory.Entry) -> Bool {
        empty[entry.file.id] == entry.file.modifiedAt
    }
}
