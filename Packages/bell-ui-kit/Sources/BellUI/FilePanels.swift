import AppKit
import SwiftUI

// How a view asks for an open or save panel. The host sets these so a panel attaches to
// its own window, or floats above a popover; left unset, the panel opens on its own.

private enum OpenPanelPresenter: EnvironmentKey {
    static let defaultValue: @MainActor (NSOpenPanel, @escaping @MainActor ([URL]) -> Void) -> Void = { panel, complete in
        panel.begin { response in
            if response == .OK { complete(panel.urls) }
        }
    }
}

private enum SavePanelPresenter: EnvironmentKey {
    static let defaultValue: @MainActor (NSSavePanel, @escaping @MainActor (URL) -> Void) -> Void = { panel, complete in
        panel.begin { response in
            if response == .OK, let url = panel.url { complete(url) }
        }
    }
}

extension EnvironmentValues {
    public var presentOpenPanel: @MainActor (NSOpenPanel, @escaping @MainActor ([URL]) -> Void) -> Void {
        get { self[OpenPanelPresenter.self] }
        set { self[OpenPanelPresenter.self] = newValue }
    }

    public var presentSavePanel: @MainActor (NSSavePanel, @escaping @MainActor (URL) -> Void) -> Void {
        get { self[SavePanelPresenter.self] }
        set { self[SavePanelPresenter.self] = newValue }
    }
}
