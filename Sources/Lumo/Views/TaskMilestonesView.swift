import BellCore
import BellUI
import SwiftUI

/// 节点 under a task's title: one row per date to meet, the name and the day editable
/// in place, with how far off it is. Nothing shows until one is added.
struct TaskMilestonesView: View {
    let task: DevTask
    let tasks: TaskStore
    /// The row just added, whose name takes the focus once it shows; cleared then.
    @Binding var focusRequest: Int?

    @FocusState private var focusedName: Int?
    @ViewState private var hoveredName: Int?
    /// The milestone whose × was clicked, waiting for its confirmation.
    @ViewState private var deleting: TaskMilestone?

    var body: some View {
        if !task.milestones.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(task.milestones.indices, id: \.self) { index in
                    row(index)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("节点")
            .confirmationDialog("删除节点「\(deleting?.name ?? "")」？",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                presenting: deleting) { milestone in
                Button("删除节点", role: .destructive) { delete(milestone) }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func row(_ index: Int) -> some View {
        let milestone = task.milestones[index]
        let overdue = task.status.isActive && milestone.daysLeft(from: Date()) < 0
        return HStack(spacing: 8) {
            Image(systemName: "flag")
                .font(.system(size: 11))
                .foregroundStyle(overdue ? Color.bellRed : .secondary)
                .frame(width: 14)
                .accessibilityHidden(true)
            // A fill on hover and while typing, so the name reads as editable.
            TextField("节点", text: nameBinding(index))
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .focused($focusedName, equals: index)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(focusedName == index || hoveredName == index ? BellLayout.controlFill : .clear,
                            in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
                .onHover { inside in
                    if inside { hoveredName = index } else if hoveredName == index { hoveredName = nil }
                }
                .frame(maxWidth: 180)
                .help("点击修改名称")
                .accessibilityLabel("节点名称")
                .task(id: focusRequest) {
                    guard focusRequest == index else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    focusedName = index
                    focusRequest = nil
                }
            DatePicker("日期", selection: dayBinding(index), displayedComponents: .date)
                .datePickerStyle(.field)
                .labelsHidden()
                .fixedSize()
            if task.status.isActive {
                Text(milestone.countdown(from: Date()))
                    .font(.rowDetail)
                    .foregroundStyle(overdue ? Color.bellRed : .secondary)
            }
            Button {
                deleting = milestone
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help("删除这个节点")
            .accessibilityLabel("删除\(milestone.name)")
        }
    }

    private func delete(_ milestone: TaskMilestone) {
        tasks.update(task.id) { current in
            guard let index = current.milestones.firstIndex(of: milestone) else { return current }
            var next = current
            next.milestones.remove(at: index)
            return next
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

    /// Given the new row's index, so its name can take the focus.
    let onAdd: (Int) -> Void

    var body: some View {
        // Wrapped from the left, so a wide column does not spread them across it.
        FlowLayout(spacing: 6) {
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
        let index = task.milestones.count
        tasks.update(task.id) { current in
            var next = current
            next.milestones.append(TaskMilestone(name: name, day: day))
            return next
        }
        onAdd(index)
    }
}
