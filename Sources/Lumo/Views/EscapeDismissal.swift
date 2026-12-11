import SwiftUI

extension View {
    /// Lets Esc put away a passing state of this view, such as a list being picked
    /// from, before it leaves the tasks page.
    func dismissedByEscape(_ active: Bool, in state: PanelState, dismiss: @escaping () -> Void) -> some View {
        modifier(EscapeDismissal(active: active, state: state, dismiss: dismiss))
    }
}

private struct EscapeDismissal: ViewModifier {
    let active: Bool
    let state: PanelState
    let dismiss: () -> Void

    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: active, initial: true) { _, active in
                state.registerTaskDismissal(id, active ? dismiss : nil)
            }
            .onDisappear { state.registerTaskDismissal(id, nil) }
    }
}
