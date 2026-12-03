import AppKit
import BellCore
import Observation
import SwiftUI

/// Which task's summary the window shows, kept outside its views so 打开 on another task
/// switches it.
@MainActor
@Observable
final class TaskSummaryWindowState {
    var taskID: UUID?
}

/// A task's summary in a window of its own, to read the whole of it and edit it beside a
/// terminal, while the panel keeps it to a line. One window, showing the last task opened.
@MainActor
final class TaskSummaryWindowController {
    private let store: SessionStore
    private let state = TaskSummaryWindowState()
    private lazy var window: NSWindow = {
        let host = NSHostingController(rootView: TaskSummaryWindowView(store: store, state: state))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 420, height: 320)
        if !window.setFrameUsingName(Self.frameName) {
            window.setContentSize(NSSize(width: 620, height: 640))
            window.center()
        }
        window.setFrameAutosaveName(Self.frameName)
        return window
    }()

    private static let frameName = "AgentBell.TaskSummary"

    init(store: SessionStore) {
        self.store = store
    }

    func show(_ id: UUID) {
        state.taskID = id
        let title = store.tasks.task(id)?.title ?? ""
        window.title = title.isEmpty ? "未命名任务" : title
        window.subtitle = "小结"
        DockPresence.show(window)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}

private struct TaskSummaryWindowView: View {
    let store: SessionStore
    let state: TaskSummaryWindowState

    @ViewState private var editing = false
    @ViewState private var copied = false

    private var task: DevTask? { state.taskID.flatMap { store.tasks.task($0) } }

    var body: some View {
        Group {
            if let task, !task.summary.isEmpty || editing {
                VStack(spacing: 0) {
                    toolbar(task)
                    Divider()
                    if editing {
                        TextEditor(text: Binding(get: { task.summary }, set: { setSummary($0, of: task.id) }))
                            .font(.system(size: 13, design: .monospaced))
                            .scrollContentBackground(.hidden)
                            .padding(.vertical, 12)
                            .centeredColumn(maxWidth: BellLayout.reportWidth)
                            .accessibilityLabel("小结原文")
                            .onExitCommand { editing = false }
                    } else {
                        ScrollView {
                            MarkdownReport(task.summary)
                                .textSelection(.enabled)
                                .workspaceColumn(maxWidth: BellLayout.reportWidth)
                        }
                    }
                }
            } else {
                ContentUnavailableView("没有小结", systemImage: "doc.text",
                                       description: Text("在任务详情里生成小结后，可以在这里看全文和编辑。"))
            }
        }
        .frame(minWidth: 420, minHeight: 320)
        .onChange(of: state.taskID) { _, _ in
            editing = false
            copied = false
        }
        // "已复制" is a moment's answer, as on a task's review reply, not a state.
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
    }

    private func toolbar(_ task: DevTask) -> some View {
        HStack(spacing: 8) {
            if let run = task.summaryRun {
                Text(run.at.formatted(.dateTime.month().day().hour().minute()) + " 生成")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
            }
            if task.sessionsAfterSummary > 0 {
                Text("之后又有 \(task.sessionsAfterSummary) 个会话")
                    .font(.rowDetail)
                    .foregroundStyle(Color.amberText)
            }
            Spacer(minLength: 8)
            Button(copied ? "已复制" : "复制为 MR 描述", systemImage: copied ? "checkmark" : "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(task.summary, forType: .string)
                copied = true
            }
            Button(editing ? "完成" : "编辑", systemImage: editing ? "checkmark" : "pencil") { editing.toggle() }
                .keyboardShortcut(editing ? KeyboardShortcut(.return, modifiers: .command) : nil)
                .help(editing ? "结束编辑（⌘↩）" : "改小结的 Markdown 原文，边改边保存")
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func setSummary(_ text: String, of id: UUID) {
        store.tasks.update(id) { current in
            var next = current
            next.summary = text
            return next
        }
    }
}
