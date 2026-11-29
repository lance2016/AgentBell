import AppKit
import BellCore
import Carbon.HIToolbox
import SwiftUI

/// Settings › 通用 › 快捷键: one row per shortcut. Click the key, then press the new
/// combination; Esc or a click elsewhere keeps the old one, Delete turns the shortcut off.
struct ShortcutRow: View {
    let shortcut: Shortcut
    let hotKeys: GlobalHotKeys

    @AppStorage private var stored: Data?
    @State private var recording = false
    @State private var monitor: Any?
    @State private var clickMonitor: Any?
    /// When a click ended recording: that same click, landing on the key, must not
    /// start it again.
    @State private var stoppedByClick: Date?

    init(shortcut: Shortcut, hotKeys: GlobalHotKeys) {
        self.shortcut = shortcut
        self.hotKeys = hotKeys
        _stored = AppStorage(shortcut.defaultsKey)
    }

    private var key: HotKey? { HotKey.stored(stored, default: shortcut.defaultKey) }

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                if key != shortcut.defaultKey && !recording {
                    Button("恢复默认") { stored = nil }
                        .buttonStyle(.link)
                }
                // Recording looks pressed in, so it is clear the next keys go here.
                if recording {
                    keyButton.buttonStyle(.borderedProminent)
                } else {
                    keyButton
                }
            }
        } label: {
            Text(shortcut.title)
            Text(caption)
                .foregroundStyle(!recording && hotKeys.taken.contains(shortcut) ? Color.bellRed : .secondary)
        }
        .onDisappear(perform: stop)
    }

    /// The width sits inside the button, so both rows' keys share one size and one
    /// trailing edge with the controls above them.
    private var keyButton: some View {
        Button {
            if recording {
                stop()
            } else if stoppedByClick.map({ Date().timeIntervalSince($0) > 1 }) ?? true {
                start()
            }
        } label: {
            Text(recording ? "按下快捷键…" : key?.label ?? "未设置")
                .frame(minWidth: 72)
        }
    }

    private var caption: String {
        if recording { return "按下组合键，需包含 ⌘、⌥ 或 ⌃；Esc 取消，Delete 关闭这个快捷键" }
        if hotKeys.taken.contains(shortcut) { return "被其他应用占用了，换一个吧" }
        return shortcut.caption
    }

    private func start() {
        recording = true
        hotKeys.setPaused(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // NSEvent is not Sendable; hand only plain values to the main actor.
            let key = HotKey(event: event)
            MainActor.assumeIsolated { record(key) }
            return nil
        }
        // A click anywhere ends recording and still does what it was for.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            MainActor.assumeIsolated {
                stoppedByClick = Date()
                stop()
            }
            return event
        }
    }

    private func record(_ key: HotKey) {
        switch Int(key.keyCode) {
        case kVK_Escape:
            stop()
        case kVK_Delete, kVK_ForwardDelete:
            GlobalHotKeys.set(nil, for: shortcut)
            stop()
        default:
            // Needs ⌘, ⌥ or ⌃; anything else keeps listening.
            guard key.isUsable else {
                NSSound.beep()
                return
            }
            GlobalHotKeys.set(key, for: shortcut)
            stop()
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        monitor = nil
        clickMonitor = nil
        guard recording else { return }
        recording = false
        hotKeys.setPaused(false)
    }
}
