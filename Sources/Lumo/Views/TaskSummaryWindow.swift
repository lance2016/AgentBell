import AppKit
import BellCore
import BellUI
import Observation
import SwiftUI

/// Which summary the window shows, kept outside its views so 打开 on another task or
/// repository switches it.
@MainActor
@Observable
final class TaskSummaryWindowState {
    var key: DeliveryKey?
}

/// A task's summary in a window of its own, to read the whole of it and edit it beside a
/// terminal, while the panel keeps it to a line. One window, showing the last task opened.
@MainActor
final class TaskSummaryWindowController {
    private let store: SessionStore
    private let state = TaskSummaryWindowState()
    private lazy var window: NSWindow = {
        let host = NSHostingController(rootView: TaskSummaryWindowView(store: store, state: state) { [weak self] in
            self?.retitle()
        })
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

    private static let frameName = "Lumo.TaskSummary"

    init(store: SessionStore) {
        self.store = store
    }

    func show(_ key: DeliveryKey) {
        state.key = key
        retitle()
        DockPresence.show(window)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// The task's title, read again when the task is renamed with the window open.
    private func retitle() {
        guard let key = state.key else { return }
        let task = store.tasks.task(key.task)
        let title = task?.title ?? ""
        window.title = title.isEmpty ? "未命名任务" : title
        window.subtitle = task?.spansRepositories == true ? "小结 · \(key.repository)" : "小结"
    }
}

private struct TaskSummaryWindowView: View {
    let store: SessionStore
    let state: TaskSummaryWindowState
    /// The task's title or repositories changed: the window's title follows.
    let retitle: () -> Void

    @ViewState private var editing = false
    @ViewState private var copied = false

    private var task: DevTask? { state.key.flatMap { store.tasks.task($0.task) } }
    private var repository: String { state.key?.repository ?? "" }

    var body: some View {
        Group {
            if let task, !task.delivery(repository).summary.isEmpty || editing {
                VStack(spacing: 0) {
                    toolbar(task)
                    Divider()
                    if editing {
                        TextEditor(text: Binding(get: { task.delivery(repository).summary },
                                                 set: { setSummary($0, of: task.id) }))
                            .font(.toolCode)
                            .scrollContentBackground(.hidden)
                            .padding(.vertical, 12)
                            .pageColumn(maxWidth: BellLayout.reportWidth)
                            .accessibilityLabel("小结原文")
                            .onExitCommand { editing = false }
                    } else {
                        ScrollView {
                            MarkdownReport(task.delivery(repository).summary)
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
        .onChange(of: state.key) { _, _ in
            editing = false
            copied = false
        }
        .onChange(of: "\(task?.title ?? "")\n\(task?.spansRepositories == true)") { _, _ in retitle() }
        // "已复制" is a moment's answer, as on a task's review reply, not a state.
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
    }

    private func toolbar(_ task: DevTask) -> some View {
        let delivery = task.delivery(repository)
        let after = task.sessionsAfterSummary(in: repository)
        return HStack(spacing: 8) {
            if let run = delivery.summaryRun {
                Text(run.at.formatted(.dateTime.month().day().hour().minute()) + " 生成")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
            }
            if after > 0 {
                Text("之后又有 \(after) 个会话")
                    .font(.rowDetail)
                    .foregroundStyle(Color.amberText)
            }
            Spacer(minLength: 8)
            Button(copied ? "已复制" : "复制为 MR 描述", systemImage: copied ? "checkmark" : "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(task.mergeRequestDescription(for: repository), forType: .string)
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
            current.updatingDelivery(repository) { delivery in
                var next = delivery
                next.summary = text
                return next
            }
        }
    }
}
