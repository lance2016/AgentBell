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
                .fixedSize()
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

/// 添加时间节点: the usual names, or one typed after.
struct AddMilestoneMenu: View {
    let task: DevTask
    let tasks: TaskStore

    var body: some View {
        Menu {
            ForEach(TaskMilestone.presets, id: \.self) { name in
                Button(name) { add(name) }
            }
            Divider()
            Button("其他…") { add("") }
        } label: {
            Label("添加时间节点", systemImage: "flag")
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .fixedSize()
        .help("记下联调、提测、上线这类日子，快到时提醒你")
    }

    /// A week from today to start with; the date is changed in its row.
    private func add(_ name: String) {
        let day = Calendar.current.date(byAdding: .day, value: 7, to: Calendar.current.startOfDay(for: Date())) ?? Date()
        tasks.update(task.id) { current in
            var next = current
            next.milestones.append(TaskMilestone(name: name.isEmpty ? "节点" : name, day: day))
            return next
        }
    }
}
