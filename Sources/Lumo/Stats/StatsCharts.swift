import BellCore
import BellUI
import Charts
import SwiftUI

/// The 数据 page's charts. One quiet colour, the system accent, as everywhere else in the
/// app; Codex, when there is any, in grey beside it.
struct StatsCharts: View {
    let report: DevReport
    let period: WeeklyPeriod

    var body: some View {
        VStack(alignment: .leading, spacing: BellLayout.sectionGap) {
            DailyPrompts(days: report.days, isMonth: period.isMonth)
            if let busiest = report.busiest, busiest.concurrency.contains(where: { $0 > 0 }) {
                BusiestDay(busiest: busiest)
            }
            WeekHeat(heat: report.heat)
            DailyTokens(days: report.days, isMonth: period.isMonth)
        }
    }
}

enum StatsCalendar {
    static let weekdays = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    static func weekday(_ date: Date) -> String {
        weekdays[(Calendar.current.component(.weekday, from: date) + 5) % 7]
    }

    /// 12月9日 周三.
    static func day(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.month, .day], from: date)
        return "\(parts.month ?? 0)月\(parts.day ?? 0)日 \(weekday(date))"
    }

    /// 周三 in a week, 9日 in a month.
    static func axisLabel(_ date: Date, isMonth: Bool) -> String {
        isMonth ? "\(Calendar.current.component(.day, from: date))日" : weekday(date)
    }
}

/// A chart's title with a line about it beside, or under it when the card is narrow.
private struct ChartHeading: View {
    let title: String
    let symbol: String
    let caption: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                WorkspaceSectionTitle(title: title, symbol: symbol).fixedSize()
                Spacer(minLength: 8)
                captionText.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                WorkspaceSectionTitle(title: title, symbol: symbol)
                captionText.fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var captionText: some View {
        Text(caption)
            .font(.rowDetail)
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }
}

private struct DailyPrompts: View {
    let days: [DevReport.Day]
    let isMonth: Bool
    @State private var selected: Date?

    private var hasCodex: Bool { days.contains { $0.codexPrompts > 0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Without a pointer on a bar, the busiest day: read without hovering.
            ChartHeading(title: "每天的提问", symbol: "text.bubble",
                         caption: selected.flatMap(caption) ?? busiest ?? "")
            Chart {
                ForEach(days) { day in
                    BarMark(x: .value("日期", day.date, unit: .day), y: .value("提问", day.claudePrompts), width: .ratio(0.6))
                        .foregroundStyle(by: .value("来源", "Claude Code"))
                        .cornerRadius(3)
                        .accessibilityLabel(StatsCalendar.day(day.date) + (hasCodex ? " Claude Code" : ""))
                        .accessibilityValue("\(day.claudePrompts) 次提问")
                    if hasCodex {
                        BarMark(x: .value("日期", day.date, unit: .day), y: .value("提问", day.codexPrompts), width: .ratio(0.6))
                            .foregroundStyle(by: .value("来源", "Codex"))
                            .cornerRadius(3)
                            .accessibilityLabel(StatsCalendar.day(day.date) + " Codex")
                            .accessibilityValue("\(day.codexPrompts) 次提问")
                    }
                }
                if let selected {
                    RuleMark(x: .value("日期", selected, unit: .day))
                        .foregroundStyle(Color.secondary.opacity(0.3))
                }
            }
            .chartForegroundStyleScale(["Claude Code": Color.bellAccent, "Codex": Color.secondary.opacity(0.5)])
            .chartLegend(hasCodex ? .visible : .hidden)
            .chartXSelection(value: $selected)
            .onHover { inside in if !inside { selected = nil } }
            .chartXAxis { dayAxis(isMonth: isMonth) }
            .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine(); AxisValueLabel() } }
            .frame(height: 170)
            .help("指针移到柱子上看当天")
        }
        .toolCard()
    }

    /// 最多：12月9日 周三 45 次提问.
    private var busiest: String? {
        guard let day = days.max(by: { $0.prompts < $1.prompts }), day.prompts > 0 else { return nil }
        return "最多：\(StatsCalendar.day(day.date)) \(day.prompts) 次提问"
    }

    private func caption(_ date: Date) -> String? {
        guard let day = days.first(where: { Calendar.current.isDate($0.date, inSameDayAs: date) }) else { return nil }
        var parts = ["\(StatsCalendar.day(day.date))", "\(day.prompts) 次提问", "\(day.sessions) 个会话"]
        if day.peak > 1 { parts.append("最多 \(day.peak) 个同时") }
        return parts.joined(separator: " · ")
    }
}

/// How many sessions worked in each five minutes of the day with the most at once.
private struct BusiestDay: View {
    let busiest: DevReport.Busiest

    var body: some View {
        let peak = busiest.concurrency.max() ?? 0
        let first = busiest.concurrency.firstIndex { $0 > 0 } ?? 0
        let last = busiest.concurrency.lastIndex { $0 > 0 } ?? UsageTally.slotsPerDay - 1
        // From the hour before the first work to the hour after the last.
        let from = max(0, first / 12 * 12 - 12), to = min(UsageTally.slotsPerDay, (last / 12 + 2) * 12)
        VStack(alignment: .leading, spacing: 10) {
            ChartHeading(title: "最忙的一天", symbol: "square.stack.3d.up",
                         caption: "\(StatsCalendar.day(busiest.date))，最多 \(peak) 个会话同时在干活")
            Chart {
                ForEach(from..<to, id: \.self) { slot in
                    AreaMark(x: .value("时间", time(slot)), y: .value("会话", busiest.concurrency[slot]))
                        .interpolationMethod(.stepEnd)
                        .foregroundStyle(Color.bellAccent.opacity(0.25))
                    LineMark(x: .value("时间", time(slot)), y: .value("会话", busiest.concurrency[slot]))
                        .interpolationMethod(.stepEnd)
                        .foregroundStyle(Color.bellAccent)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
            }
            .chartYScale(domain: 0...max(peak, 1))
            .chartYAxis {
                AxisMarks(position: .leading, values: .stride(by: 1)) { _ in AxisGridLine(); AxisValueLabel() }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 2)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let date = value.as(Date.self) { Text("\(Calendar.current.component(.hour, from: date)):00") }
                    }
                }
            }
            .frame(height: 130)
            .accessibilityLabel("\(StatsCalendar.day(busiest.date))每五分钟同时干活的会话数，最多 \(peak) 个")
        }
        .toolCard()
    }

    /// The slot's clock time that day, right on a day that gains or loses an hour too.
    private func time(_ slot: Int) -> Date {
        let minutes = slot * UsageTally.slotMinutes
        return Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: busiest.date)
            ?? busiest.date
    }
}

/// Prompts by weekday and hour: when the work happens.
private struct WeekHeat: View {
    let heat: [[Int]]

    var body: some View {
        let most = max(heat.flatMap { $0 }.max() ?? 0, 1)
        VStack(alignment: .leading, spacing: 10) {
            ChartHeading(title: "什么时候在提问", symbol: "calendar",
                         caption: "颜色越深，那个钟点提问越多；最多一格 \(most) 次")
            // Plotted on numbers, each cell an hour wide and a row tall: Monday on top.
            Chart {
                ForEach(0..<7, id: \.self) { weekday in
                    ForEach(0..<24, id: \.self) { hour in
                        let count = heat[weekday][hour]
                        let row = 6 - weekday
                        RectangleMark(xStart: .value("钟点", Double(hour) + 0.05), xEnd: .value("钟点", Double(hour) + 0.95),
                                      yStart: .value("星期", Double(row) + 0.08), yEnd: .value("星期", Double(row) + 0.92))
                            .foregroundStyle(count == 0 ? Color.secondary.opacity(0.08)
                                : Color.bellAccent.opacity(0.18 + 0.82 * Double(count) / Double(most)))
                            .cornerRadius(2)
                            .accessibilityLabel("\(StatsCalendar.weekdays[weekday]) \(hour) 点")
                            .accessibilityValue("\(count) 次提问")
                    }
                }
            }
            .chartXScale(domain: 0...24)
            .chartYScale(domain: 0...7)
            .chartXAxis {
                AxisMarks(values: Array(stride(from: 0, to: 24, by: 3))) { value in
                    AxisValueLabel { Text("\(value.as(Int.self) ?? 0):00") }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: (0..<7).map { Double($0) + 0.5 }) { value in
                    AxisValueLabel { Text(StatsCalendar.weekdays[6 - Int(value.as(Double.self) ?? 0)]) }
                }
            }
            .frame(height: 150)
        }
        .toolCard()
    }
}

private struct DailyTokens: View {
    let days: [DevReport.Day]
    let isMonth: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            WorkspaceSectionTitle(title: "每天输出的 token", symbol: "number")
            Chart(days) { day in
                BarMark(x: .value("日期", day.date, unit: .day), y: .value("输出", day.output), width: .ratio(0.6))
                    .foregroundStyle(Color.bellAccent)
                    .cornerRadius(3)
                    .accessibilityLabel(StatsCalendar.day(day.date))
                    .accessibilityValue("输出 \(StatsFormat.tokens(day.output)) token")
            }
            .chartXAxis { dayAxis(isMonth: isMonth) }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine()
                    AxisValueLabel { Text(StatsFormat.tokens(value.as(Int.self) ?? 0)) }
                }
            }
            .frame(height: 130)
        }
        .toolCard()
    }
}

/// A label per day in a week; every few days in a month.
/// A label under every day in a week; on the 1st, 6th, 11th… in a month. One mark a day,
/// so each label is centred under its own bar.
private func dayAxis(isMonth: Bool) -> some AxisContent {
    AxisMarks(values: .stride(by: .day)) { value in
        if let date = value.as(Date.self), !isMonth || Calendar.current.component(.day, from: date) % 5 == 1 {
            AxisValueLabel(centered: true) { Text(StatsCalendar.axisLabel(date, isMonth: isMonth)) }
        }
    }
}
