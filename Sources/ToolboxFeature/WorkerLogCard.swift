import AppKit
import BellCore
import BellUI
import SwiftUI

/// A pasted room name to the OSS folders holding that conversation's logs, for one
/// environment and day: the worker's folder for the room, and the api's and scheduler's
/// folders for the day, each opened in the OSS console or copied as a path. The
/// environments come from the private toolbox file, never from the code.
struct WorkerLogCard: View {
    /// Not empty: the toolbox shows this card only when there are some.
    let environments: [WorkerLogPath.Environment]
    @AppStorage("workerLog.environment") private var environmentName = ""
    @State private var room = ""
    /// The day as the picker shows it; robot's folders are in China time.
    @State private var date = WorkerLogPath.todayInChina()
    @State private var copied: WorkerLogPath.Service?

    /// The one picked last, or the first when that one is gone from the file.
    private var environment: WorkerLogPath.Environment {
        environments.first { $0.name == environmentName } ?? environments[0]
    }

    private var production: Bool { ToolEnvironment.isProduction(environment.name) }
    private var environmentLabel: String { production ? "正式" : environment.name }

    private var parsedRoom: WorkerLogPath.Room? { WorkerLogPath.Room(room) }

    private func directory(_ service: WorkerLogPath.Service) -> String? {
        parsedRoom.map {
            WorkerLogPath.directory(service: service, room: $0, environment: environment, day: WorkerLogPath.day(date))
        }
    }

    private func consoleURL(_ service: WorkerLogPath.Service) -> URL? {
        directory(service).flatMap { WorkerLogPath.consoleURL(directory: $0, environment: environment) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkspaceSectionTitle(title: "会话日志", symbol: "doc.text.magnifyingglass")
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    fieldLabel("房间名")
                    TextField("房间名", text: $room, prompt: Text("53516160-6dxsa53Y…"))
                        .labelsHidden()
                        .font(.toolCode)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { open(.worker) }
                        .onChange(of: room) { copied = nil }
                }
                GridRow {
                    fieldLabel("环境")
                    environmentPicker.onChange(of: environmentName) { copied = nil }
                }
                GridRow {
                    fieldLabel("日期")
                    dateControls.onChange(of: date) { copied = nil }
                }
            }
            if !room.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                CardDivider()
                result
            }
        }
        .toolCard()
        .task(id: copied) {
            guard copied != nil else { return }
            do {
                try await Task.sleep(for: .seconds(1.5))
                copied = nil
            } catch {}
        }
    }

    private var environmentPicker: some View {
        Picker("环境", selection: Binding(get: { environment.name }, set: { environmentName = $0 })) {
            ForEach(environments, id: \.name) { env in
                Text(ToolEnvironment.isProduction(env.name) ? "正式 · \(env.name)" : env.name).tag(env.name)
            }
        }
        .labelsHidden()
        // As wide as the longest name: 「正式 · …」 must read in full, it is what tells them apart.
        .fixedSize()
        .help(environment.name)
    }

    private var dateControls: some View {
        HStack(spacing: 8) {
            DatePicker("日期", selection: $date, displayedComponents: .date)
                .labelsHidden()
            Button("今天") { date = WorkerLogPath.todayInChina() }
                .buttonStyle(.link)
                .disabled(WorkerLogPath.day(date) == WorkerLogPath.day(WorkerLogPath.todayInChina()))
                .help("北京时间的今天")
        }
        .fixedSize()
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title)
            .font(.rowDetail)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }

    @ViewBuilder private var result: some View {
        if parsedRoom != nil {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(WorkerLogPath.Service.allCases, id: \.self) { service in
                    serviceRow(service)
                }
                Text("日期按北京时间。api 和 scheduler 的日志不按会话分，打开的是当天的 global 目录，按小时分文件。会话跨过零点时，前一天的目录里也有日志。")
                    .font(.rowMeta)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            InlineError("房间名应该是数字设备号、-、22 位会话 ID，比如 53516160-6dxsa53YwgLc3Nw9LG1EJl")
        }
    }

    @ViewBuilder private func serviceRow(_ service: WorkerLogPath.Service) -> some View {
        if let directory = directory(service) {
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        serviceLabel(service).fixedSize()
                        Spacer(minLength: 4)
                        serviceActions(service)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        serviceLabel(service)
                        serviceActions(service)
                    }
                }
                Text(verbatim: directory)
                    .font(.toolCode)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
            }
        }
    }

    private func serviceLabel(_ service: WorkerLogPath.Service) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: service.rawValue).font(.rowDetail.weight(.semibold))
            ToolEnvironmentBadge(label: environmentLabel, production: production)
        }
    }

    private func serviceActions(_ service: WorkerLogPath.Service) -> some View {
        HStack(spacing: 6) {
            Button { open(service) } label: {
                Label("打开 OSS", systemImage: "safari")
            }
            .buttonStyle(.bordered)
            .tint(service == .worker ? .accentColor : nil)
            .disabled(consoleURL(service) == nil)
            .accessibilityLabel("\(service.rawValue)，\(environmentLabel)，打开 OSS")
            .help(service == .worker ? "在浏览器打开这个会话的 worker 日志目录（在房间名里按回车也可以）"
                                     : "在浏览器打开当天的 \(service.rawValue) 日志目录")
            Button { copy(service) } label: {
                Label(copied == service ? "已复制" : "复制路径",
                      systemImage: copied == service ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("\(service.rawValue)，\(environmentLabel)，\(copied == service ? "已复制" : "复制路径")")
        }
        .controlSize(.small)
        .fixedSize()
    }

    private func open(_ service: WorkerLogPath.Service) {
        guard let url = consoleURL(service) else { return }
        NSWorkspace.shared.open(url)
    }

    private func copy(_ service: WorkerLogPath.Service) {
        guard let directory = directory(service) else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(directory, forType: .string) { copied = service }
    }
}
