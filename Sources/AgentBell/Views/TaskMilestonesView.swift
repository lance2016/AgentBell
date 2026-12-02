import BellCore
import SwiftUI

/// 时间节点 under a task's title: one row per date to meet, the name and the day editable
/// in place, with how far off it is. Nothing shows until one is added.
struct TaskMilestonesView: View {
    let task: DevTask
    let tasks: TaskStore

    var body: some View {
        if !task.milestones.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(task.milestones.indices, id: \.self) { index in
                    row(index)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("时间节点")
        }
    }

    private func row(_ index: Int) -> some View {
        let milestone = task.milestones[index]
        let overdue = task.status != .done && milestone.daysLeft(from: Date()) < 0
        return HStack(spacing: 8) {
            Image(systemName: "flag")
                .font(.system(size: 11))
                .foregroundStyle(overdue ? Color.bellRed : .secondary)
                .frame(width: 14)
                .accessibilityHidden(true)
            TextField("节点", text: nameBinding(index))
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .frame(maxWidth: 180)
                .accessibilityLabel("节点名称")
            DatePicker("日期", selection: dayBinding(index), displayedComponents: .date)
                .datePickerStyle(.field)
                .labelsHidden()
                .fixedSize()
            if task.status != .done {
                Text(milestone.countdown(from: Date()))
                    .font(.rowDetail)
                    .foregroundStyle(overdue ? Color.bellRed : .secondary)
            }
            Button {
                tasks.update(task.id) { current in
                    var next = current
                    if next.milestones.indices.contains(index) { next.milestones.remove(at: index) }
                    return next
                }
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help("删除这个节点")
            .accessibilityLabel("删除\(milestone.name)")
        }
    }

    private func nameBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: { task.milestones.indices.contains(index) ? task.milestones[index].name : "" },
            set: { value in change(index) { $0.name = value.replacingOccurrences(of: "\n", with: " ") } }
        )
    }

    private func dayBinding(_ index: Int) -> Binding<Date> {
        Binding(
            get: { task.milestones.indices.contains(index) ? task.milestones[index].day : Date() },
            set: { value in change(index) { $0.day = Calendar.current.startOfDay(for: value) } }
        )
    }

    private func change(_ index: Int, _ edit: (inout TaskMilestone) -> Void) {
        tasks.update(task.id) { current in
            guard current.milestones.indices.contains(index) else { return current }
            var next = current
            edit(&next.milestones[index])
            return next
        }
    }
}

/// Preset names for a new date; the name and date can be edited in its row.
struct AddMilestoneButtons: View {
    let task: DevTask
    let tasks: TaskStore

    let onAdd: () -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 58), alignment: .leading)], spacing: 6) {
            ForEach(TaskMilestone.presets, id: \.self) { name in
                Button(name) { add(name) }
            }
            Button("自定义") { add("新节点") }
        }
        .controlSize(.small)
    }

    /// A week from today to start with; the date is changed in its row.
    private func add(_ name: String) {
        let day = Calendar.current.date(byAdding: .day, value: 7, to: Calendar.current.startOfDay(for: Date())) ?? Date()
        tasks.update(task.id) { current in
            var next = current
            next.milestones.append(TaskMilestone(name: name, day: day))
            return next
        }
        onAdd()
    }
}
