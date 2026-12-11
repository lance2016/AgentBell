import BellCore
import BellUI
import SwiftUI

/// A Unix timestamp or a date from a log, written every way the logs and databases
/// write it. Empty, it shows the time now.
struct TimestampCard: View {
    @Bindable private var inputs = ToolboxInputs.shared

    private var reading: Timestamp.Reading? { Timestamp.read(inputs.timestamp, timeZone: .current) }
    private var isEmpty: Bool { inputs.timestamp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkspaceSectionTitle(title: "时间戳", symbol: "clock")
            HStack(spacing: 8) {
                TextField("时间戳或日期", text: $inputs.timestamp, prompt: Text("1765200605 或 2025-12-08 21:30:05"))
                    .labelsHidden()
                    .font(.toolCode)
                    .textFieldStyle(.roundedBorder)
                Button("现在") { inputs.timestamp = String(Int(Date.now.timeIntervalSince1970)) }
                    .buttonStyle(.bordered)
                    .help("填入当前的 Unix 秒")
            }
            CardDivider()
            if isEmpty {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    rows(for: Date(timeIntervalSince1970: context.date.timeIntervalSince1970.rounded(.down)))
                }
            } else if let reading {
                rows(for: reading.date)
                Text(note(for: reading))
                    .font(.rowMeta)
                    .foregroundStyle(.secondary)
            } else {
                InlineError("认不出来：支持 10 到 19 位的数字，或 2025-12-08 21:30:05 这样的日期")
            }
        }
        .toolCard()
    }

    private func rows(for date: Date) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
            ForEach(Timestamp.rows(for: date, timeZone: .current)) { row in
                ToolValueRow(title: row.title, value: row.value)
            }
        }
    }

    private func note(for reading: Timestamp.Reading) -> String {
        let relative = reading.date.formatted(.relative(presentation: .named))
        switch reading {
        case .unix(_, let unit): return "按\(unit.title)读取，\(relative)"
        case .text(_, zoneAssumed: true): return "没写时区，按本机时区读取，\(relative)"
        case .text: return relative
        }
    }
}
