import BellCore

enum SessionListKey { case previous, next, open }

extension PanelState {
    /// Only the focused session list handles these keys, never the workspace as a
    /// whole. Return requires a visible highlight explicitly set with the arrows.
    func handleSessionListKey(_ key: SessionListKey, focused: Bool, visible: [Session],
                              using activate: (Session) -> Void) -> Bool {
        guard focused, !visible.isEmpty else { return false }
        switch key {
        case .previous: moveSelection(by: -1, visible: visible)
        case .next: moveSelection(by: 1, visible: visible)
        case .open:
            guard selectionShown else { return false }
            return activateSelectedSession(in: visible, using: activate)
        }
        return true
    }

    /// Return goes to the current row in the visible result set. A stale selection
    /// never opens a terminal, and a duplicate display name cannot pick the wrong row.
    func activateSelectedSession(in visible: [Session], using activate: (Session) -> Void) -> Bool {
        guard let id = selectedID, let session = visible.first(where: { $0.id == id }) else { return false }
        activate(session)
        return true
    }

    /// ⌘I: the selected row's detail, only while the row shows as selected, so the key
    /// never opens a session nobody can see picked.
    func openSelectedDetail(in visible: [Session]) -> Bool {
        guard selectionShown, let id = selectedID, visible.contains(where: { $0.id == id }) else { return false }
        detailID = id
        return true
    }
}
