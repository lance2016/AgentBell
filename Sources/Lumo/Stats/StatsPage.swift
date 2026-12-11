import BellCore
import BellUI
import SwiftUI

/// 数据: how much one worked with AI in a week or a month, read from the session
/// files (`StatsLedger`), git, tasks and reviews. Counts only; nothing said is shown.
struct StatsPage: View {
    @Bindable var stats: StatsStore
    let tasks: TaskStore
    let reviews: ReviewStore

    /// The period stays on top; the figures scroll under it across the whole pane.
    var body: some View {
        VStack(spacing: 0) {
            toolbar
            ScrollView {
                VStack(alignment: .leading, spacing: BellLayout.sectionGap) {
                    content
                }
                .workspaceColumn()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear(perform: stats.pageAppeared)
        .onDisappear(perform: stats.pageDisappeared)
    }

    private var toolbar: some View {
        WorkspaceToolbar(columnWidth: BellLayout.workspaceWidth) {
            Picker("时间", selection: $stats.period) {
                ForEach(WeeklyPeriod.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Text(WeeklyPeriod.days(stats.period.interval()))
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } trailing: {
            if stats.updating {
                ProgressView().controlSize(.small)
                Text("正在读取会话记录…").font(.rowDetail).foregroundStyle(.secondary).lineLimit(1)
            } else if let failure = stats.saveFailure {
                InlineError("统计没能存下来，下次要重新读取")
                    .lineLimit(1)
                    .help(failure)
            }
            Button { stats.refresh() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                .disabled(stats.updating)
                .help("重新读取有变化的会话记录和提交")
        }
    }

    @ViewBuilder private var content: some View {
        if let report = stats.report, !stats.firstRead {
            if report.isEmpty {
                ContentUnavailableView("这段时间没有会话记录", systemImage: "chart.bar",
                                       description: Text("Claude Code 和 Codex 的会话会自动统计进来。"))
                    .workspaceEmptyState()
            } else {
                StatsFigures(report: report, previous: stats.previous, git: stats.git, comparedTo: comparison)
                StatsCharts(report: report, period: stats.period)
                StatsProjects(projects: report.projects)
                delivery(report)
            }
        } else {
            ContentUnavailableView {
                Label("正在统计", systemImage: "chart.bar")
            } description: {
                Text("第一次要读完 Claude Code 和 Codex 留下的所有会话记录，可能要半分钟。以后只读有变化的。")
            }
            .workspaceEmptyState()
        }
    }

    private var comparison: String {
        switch stats.period {
        case .thisWeek: "比上周同期"
        case .lastWeek: "比前一周"
        case .thisMonth: "比上月同期"
        case .lastMonth: "比前一个月"
        }
    }

    private func delivery(_ report: DevReport) -> some View {
        let interval = stats.period.interval()
        let created = tasks.tasks.count { interval.contains($0.createdAt) }
        let merged = tasks.tasks.reduce(0) { sum, task in
            sum + task.mergeRequests.count { $0.mergedAt.map(interval.contains) ?? false }
        }
        let reviewed = reviews.records.count { interval.contains($0.finishedAt) }
        let lines = stats.git.map { "+\(StatsFormat.count($0.added)) / −\(StatsFormat.count($0.deleted)) 行" } ?? "…"
        let tokens = report.totals
        return VStack(alignment: .leading, spacing: 12) {
            WorkspaceSectionTitle(title: "交付和用量", symbol: "shippingbox")
            // As many columns as fit: a narrow pane stacks them rather than wrap the figures.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 24, alignment: .topLeading)],
                      alignment: .leading, spacing: 8) {
                StatsLine(label: "新建任务", value: "\(created) 个")
                StatsLine(label: "合并的 MR", value: "\(merged) 个")
                StatsLine(label: "代码审查", value: "\(reviewed) 次")
                StatsLine(label: "代码改动", value: lines)
                StatsLine(label: "输入 token", value: StatsFormat.tokens(tokens.input))
                StatsLine(label: "输出 token", value: StatsFormat.tokens(tokens.output))
                StatsLine(label: "缓存命中", value: tokens.cacheHitRate.map { "\(Int(($0 * 100).rounded()))%" } ?? "—")
                StatsLine(label: "有 AI 在干活的时长", value: StatsFormat.duration(tokens.activeMinutes))
                StatsLine(label: "有提问的天数", value: "\(tokens.activeDays) 天")
            }
            Text("代码改动只算你自己的提交，所有分支，不含合并提交。有 AI 在干活的时长：至少有一个会话在干活的时间，几个会话同时干活只算一次。")
                .font(.rowMeta)
                .foregroundStyle(.tertiary)
        }
        .toolCard()
    }
}

/// The row of headline figures, each with its change from the period before.
struct StatsFigures: View {
    let report: DevReport
    let previous: DevReport?
    let git: GitActivity?
    let comparedTo: String

    var body: some View {
        let now = report.totals
        let before = previous?.totals
        // Three across when there is room, fewer in a narrow pane, so no figure wraps.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: BellLayout.sectionGap)],
                  spacing: BellLayout.sectionGap) {
            tile("提问", "\(now.prompts)", now.prompts, before?.prompts, unit: "次")
            tile("会话", "\(now.sessions)", now.sessions, before?.sessions, unit: "个")
            tile("项目", "\(now.projects)", now.projects, before?.projects, unit: "个")
            tile("会话干活总时长", StatsFormat.duration(now.busyMinutes), now.busyMinutes, before?.busyMinutes, unit: "分钟",
                 note: "每个会话干活的时间加起来，几个同时干活会各算一份")
            tile("最多同时干活的会话", "\(now.peak)", now.peak, before?.peak, unit: "个")
            tile("提交", git.map { "\($0.commits)" } ?? "…", nil, nil, unit: "次", note: "你自己的 git 提交")
        }
    }

    private func tile(_ label: String, _ value: String, _ now: Int?, _ before: Int?, unit: String,
                      note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.rowDetail).foregroundStyle(.secondary)
            Text(value).font(.system(size: 22, weight: .semibold)).monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(change(now, before, unit: unit) ?? note ?? " ")
                .font(.rowMeta)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .toolCard()
        .accessibilityElement(children: .combine)
        .help([note, change(now, before, unit: unit)].compactMap { $0 }.joined(separator: "\n"))
    }

    /// 比上周同期多 12 次. Plain text, no colour: more is not always better.
    private func change(_ now: Int?, _ before: Int?, unit: String) -> String? {
        guard let now, let before else { return nil }
        if now == before { return "\(comparedTo)持平" }
        let difference = abs(now - before)
        let amount = unit == "分钟" ? StatsFormat.duration(difference) : "\(difference) \(unit)"
        return "\(comparedTo)\(now > before ? "多" : "少") \(amount)"
    }
}

/// Projects by working time, the first few shown.
struct StatsProjects: View {
    let projects: [DevReport.Project]
    @State private var expanded = false
    private static let folded = 6

    var body: some View {
        let shown = expanded ? projects : Array(projects.prefix(Self.folded))
        let longest = max(projects.first?.busyMinutes ?? 1, 1)
        VStack(alignment: .leading, spacing: 10) {
            WorkspaceSectionTitle(title: "项目", symbol: "folder")
            ForEach(shown) { project in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(project.name).font(.rowTitle).lineLimit(1)
                        Spacer(minLength: 8)
                        Text("\(StatsFormat.duration(project.busyMinutes)) · \(project.prompts) 次提问 · \(project.sessions) 个会话")
                            .font(.rowDetail)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    GeometryReader { geometry in
                        Capsule()
                            .fill(Color.bellAccent)
                            .frame(width: max(4, geometry.size.width * CGFloat(project.busyMinutes) / CGFloat(longest)))
                    }
                    .frame(height: 6)
                    .accessibilityHidden(true)
                }
                .help(project.root)
                .accessibilityElement(children: .combine)
            }
            if projects.count > Self.folded {
                FoldRow(hidden: projects.count - Self.folded, unit: "个项目", expanded: $expanded)
            }
        }
        .toolCard()
    }
}

struct StatsLine: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.rowMeta).foregroundStyle(.secondary)
            Text(value).font(.rowTitle).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

enum StatsFormat {
    /// 3 小时 25 分, 45 分, 0 分.
    static func duration(_ minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest) 分" }
        return rest == 0 ? "\(hours) 小时" : "\(hours) 小时 \(rest) 分"
    }

    /// 365 万, 20.4 亿, 812.
    static func tokens(_ value: Int) -> String {
        if value >= 100_000_000 { return String(format: "%.1f 亿", Double(value) / 100_000_000) }
        if value >= 10_000 { return "\(Int((Double(value) / 10_000).rounded())) 万" }
        return "\(value)"
    }

    /// 12,345.
    static func count(_ value: Int) -> String {
        value.formatted(.number.grouping(.automatic))
    }
}
