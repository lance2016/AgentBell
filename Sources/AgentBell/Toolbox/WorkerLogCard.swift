import AppKit
import BellCore
import SwiftUI

/// A pasted room name to the OSS folder holding that conversation's worker logs, for
/// one environment and day: opened in the OSS console, or copied as a path. The
/// environments come from the private toolbox file, never from the code.
struct WorkerLogCard: View {
    /// Not empty: the toolbox shows this card only when there are some.
    let environments: [WorkerLogPath.Environment]
    @AppStorage("workerLog.environment") private var environmentName = ""
    @AppStorage("workerLog.developer") private var developer = WorkerLogPath.defaultDeveloper
    @State private var room = ""
    @State private var date = Date()
    @State private var copyTime: Date?

    /// The one picked last, or the first when that one is gone from the file.
    private var environment: WorkerLogPath.Environment {
        environments.first { $0.name == environmentName } ?? environments[0]
    }

    private var directory: String? {
        WorkerLogPath.directory(room: room, environment: environment, date: date, developer: developer)
    }

    private var consoleURL: URL? {
        directory.flatMap { WorkerLogPath.consoleURL(directory: $0, environment: environment) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    fieldLabel("房间名")
                    TextField("房间名", text: $room, prompt: Text("53516160-6dxsa53Y…"))
                        .labelsHidden()
                        .font(.system(size: 12, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(open)
                        .onChange(of: room) { copyTime = nil }
                }
                GridRow {
                    fieldLabel("环境")
                    HStack(spacing: 12) {
                        Picker("环境", selection: Binding(get: { environment.name },
                                                         set: { environmentName = $0 })) {
                            ForEach(environments, id: \.name) { env in
                                Text(env.name).tag(env.name)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        DatePicker("日期", selection: $date, displayedComponents: .date)
                            .labelsHidden()
                            .fixedSize()
                        Button("今天") { date = Date() }
                            .buttonStyle(.link)
                            .disabled(Calendar.current.isDateInToday(date))
                    }
                    .onChange(of: environmentName) { copyTime = nil }
                    .onChange(of: date) { copyTime = nil }
                }
                if environment.developerFolder {
                    GridRow {
                        fieldLabel("开发者")
                        TextField("开发者", text: $developer, prompt: Text(WorkerLogPath.defaultDeveloper))
                            .labelsHidden()
                            .font(.system(size: 12, design: .monospaced))
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 180)
                            .help("这个环境的日志多一层 DEVELOPER 目录，没设时是 python")
                            .onChange(of: developer) { copyTime = nil }
                    }
                }
                if !room.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    GridRow {
                        fieldLabel("目录")
                        result
                    }
                }
            }
        }
        .padding(14)
        .modifier(SessionGroupSurface())
        .task(id: copyTime) {
            guard copyTime != nil else { return }
            do {
                try await Task.sleep(for: .seconds(1.5))
                copyTime = nil
            } catch {}
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "doc.text.magnifyingglass")
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("会话日志")
                    .font(.rowTitle)
                    .accessibilityAddTraits(.isHeader)
                Text("粘贴房间名，找到这个会话的 worker 日志在 OSS 上的目录")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            ToolboxConfigMenu()
        }
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title)
            .font(.rowDetail)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }

    @ViewBuilder private var result: some View {
        if let directory {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: directory)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
                HStack(spacing: 8) {
                    Button(action: open) {
                        Label("在 OSS 控制台打开", systemImage: "safari")
                    }
                    .buttonStyle(.borderedProminent)
                    .help("在浏览器里打开这个目录（在房间名里按回车也可以）")
                    Button(action: copy) {
                        Label(copyTime == nil ? "复制路径" : "已复制",
                              systemImage: copyTime == nil ? "doc.on.doc" : "checkmark")
                            .fixedSize()
                    }
                    .buttonStyle(.bordered)
                    .help("复制 OSS 里的目录路径，用于 ossutil 或贴给同事")
                }
                Text("会话跨过零点时，前一天的目录里也有日志")
                    .font(.rowMeta)
                    .foregroundStyle(.secondary)
            }
        } else {
            InlineError("房间名应该是「用户 ID-会话 ID」，比如 53516160-6dxsa53YwgLc3Nw9LG1EJl")
        }
    }

    private func open() {
        guard let consoleURL else { return }
        NSWorkspace.shared.open(consoleURL)
    }

    private func copy() {
        guard let directory else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(directory, forType: .string) { copyTime = .now }
    }
}
