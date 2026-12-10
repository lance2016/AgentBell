import AppKit
import BellCore
import BellUI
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
    @State private var lease: UUID?
    @State private var recorderWindow: Int?
    @State private var attemptError: String?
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
                    // One that starts unset goes back to unset.
                    Button(shortcut.defaultKey == nil ? "清除" : "恢复默认") {
                        assign(shortcut.defaultKey, restoreDefault: true)
                    }
                    .buttonStyle(.link)
                }
                if hotKeys.taken.contains(shortcut) && !recording {
                    Button("重试") {
                        attemptError = nil
                        hotKeys.apply()
                    }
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
                .foregroundStyle(attemptError != nil || hotKeys.taken.contains(shortcut) ? Color.bellRed : .secondary)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notice in
            if let recorderWindow, (notice.object as? NSWindow)?.windowNumber == recorderWindow { stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stop() }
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
        if let attemptError { return attemptError }
        if recording { return "按下组合键，需包含 ⌘、⌥ 或 ⌃；Esc 取消，Delete 关闭这个快捷键" }
        if hotKeys.taken.contains(shortcut) {
            if let active = hotKeys.activeKey(for: shortcut) { return "无法注册，仍在使用 \(active.label)" }
            return "无法注册，可能被系统或其他应用占用"
        }
        return shortcut.caption
    }

    private func start() {
        guard let windowNumber = NSApp.keyWindow?.windowNumber,
              let id = hotKeys.beginRecording(in: windowNumber, receive: record) else { return }
        recorderWindow = windowNumber
        lease = id
        attemptError = nil
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Settings must still own focus. Leave other windows' keys untouched.
            let key = HotKey(event: event)
            let destination = event.windowNumber
            let isRepeated = event.isARepeat
            let handled = MainActor.assumeIsolated {
                guard destination == recorderWindow else { stop(); return false }
                if !isRepeated { record(key) }
                return true
            }
            return handled ? nil : event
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
            assign(nil)
        default:
            // Needs ⌘, ⌥ or ⌃; anything else keeps listening.
            guard key.isUsable else {
                NSSound.beep()
                return
            }
            // Taken globally, ⌘C or ⌘Q would stop working in every app.
            guard !key.isReserved else {
                attemptError = "\(key.label) 留给系统用，换一个组合"
                NSSound.beep()
                return
            }
            assign(key)
        }
    }

    private func assign(_ key: HotKey?, restoreDefault: Bool = false) {
        switch hotKeys.assign(key, for: shortcut, restoreDefault: restoreDefault) {
        case .saved:
            attemptError = nil
            stop()
        case .sameAs(let other):
            attemptError = "与「\(other.title)」重复；原快捷键未更改"
        case .unavailable:
            attemptError = "\(key?.label ?? "这个快捷键") 无法注册；原快捷键未更改"
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        monitor = nil
        clickMonitor = nil
        if let lease { hotKeys.finishRecording(lease) }
        lease = nil
        recorderWindow = nil
        recording = false
    }
}
