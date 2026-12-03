import BellCore
import SwiftUI

/// 作息 in Settings › 提醒: working hours and lunch, which the every-so-often reminders
/// keep to, and the holiday schedule behind 工作日.
struct WorkScheduleSection: View {
    let holidays: HolidayUpdater
    @AppStorage(DailyReminders.scheduleKey) private var saved = Data()

    private var schedule: WorkSchedule { WorkSchedule.decode(saved) }

    var body: some View {
        Section {
            LabeledContent("上班时间") {
                TimeSpanPicker(start: field(\.start), end: field(\.end))
            }
            LabeledContent("午休") {
                HStack(spacing: 8) {
                    if schedule.lunchOn {
                        TimeSpanPicker(start: field(\.lunchStart), end: field(\.lunchEnd))
                    }
                    Toggle("午休", isOn: field(\.lunchOn))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
            }
            if let problem = schedule.problem {
                InlineError(problem)
            }
            LabeledContent {
                HStack(spacing: 8) {
                    holidayStatus
                    Button("检查更新") { Task { await holidays.refresh(force: true) } }
                        .disabled(holidays.state == .checking)
                }
            } label: {
                Text("节假日数据")
                Text("「工作日」遇到法定假日不响，调休补班照常响")
            }
            .help("缺哪年就自动下载，不带个人信息")
        } header: {
            Text("作息")
        } footer: {
            Text("久坐这类每隔一段时间的提醒，只在上班时间里响，午休不响")
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func field<Value>(_ path: WritableKeyPath<WorkSchedule, Value>) -> Binding<Value> {
        Binding {
            schedule[keyPath: path]
        } set: { value in
            var edited = schedule
            edited[keyPath: path] = value
            if let data = try? JSONEncoder().encode(edited) { saved = data }
        }
    }

    /// How far the schedule reaches; past it, 工作日 is Monday to Friday.
    @ViewBuilder private var holidayStatus: some View {
        switch holidays.state {
        case .checking:
            ProgressView().controlSize(.small)
            Text("正在检查…").foregroundStyle(.secondary)
        case .failed(let reason):
            Text(reason).foregroundStyle(Color.bellRed)
        case .idle:
            let year = Calendar.current.component(.year, from: Date())
            if let last = holidays.calendar.lastYear, last >= year {
                // A plain string: an Int in a localized key comes out as "2,027".
                Text("已更新到 \(String(last)) 年").foregroundStyle(.secondary)
            } else {
                Text("还没有今年的，暂按周一到周五").foregroundStyle(.secondary)
            }
        }
    }
}

/// From and to, on one line; the times are minutes from midnight.
private struct TimeSpanPicker: View {
    let start: Binding<Int>
    let end: Binding<Int>

    var body: some View {
        HStack(spacing: 4) {
            DatePicker("开始", selection: Self.date(start), displayedComponents: .hourAndMinute)
            Text("–").foregroundStyle(.secondary)
            DatePicker("结束", selection: Self.date(end), displayedComponents: .hourAndMinute)
        }
        .labelsHidden()
        .datePickerStyle(.field)
        .fixedSize()
    }

    /// The pickers work on dates; only the hour and minute are kept.
    private static func date(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60,
                                  second: 0, of: Date()) ?? Date()
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            minutes.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        }
    }
}
