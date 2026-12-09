import BellCore
import SwiftUI

/// Settings › 定时提醒: a list as tall as its rows, the page scrolling past them. Double-click
/// a row, or select it and press Return or the pencil, to change it. Under it the working
/// day the every-so-often ones keep to.
struct ReminderSettings: View {
    let holidays: HolidayUpdater
    let notifier: Notifier
    @AppStorage(DailyReminders.listKey) private var saved = Data()
    @State private var selection: UUID?
    /// The row whose editor is open.
    @State private var editing: UUID?
    /// The reminder as it was when its editor opened; nil for one just added.
    @State private var original: DailyReminder?
    /// The reminder asked about before it goes: there is no undo.
    @State private var removing: UUID?
    @AppStorage(DailyReminders.scheduleKey) private var savedSchedule = Data()

    /// Room for the empty list's hint.
    private static let minimumRows = 3
    /// Past this the list scrolls inside its box, so 作息 below stays in reach; UI_DESIGN.md §6.
    private static let maximumRows = 6
    private static let rowHeight: CGFloat = 38

    /// In the order they go off.
    private var reminders: [DailyReminder] {
        DailyReminder.decode(saved).sorted { ($0.hour, $0.minute) < ($1.hour, $1.minute) }
    }

    var body: some View {
        Form {
            Section { SettingsPaneHeader(.reminders) }
            if !notifier.hasEnabledDeliveryChannel && notifier.permission != .unknown {
                Section {
                    Label("系统通知和气泡都关着，到点不会提醒。可以在「通知」里打开", systemImage: "bell.slash")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    list
                    HStack(spacing: 0) {
                        addMenu
                        Button {
                            removing = selection
                        } label: {
                            Image(systemName: "minus").frame(width: 24, height: 20)
                        }
                        .disabled(selection == nil)
                        .help("删除选中的提醒")
                        .accessibilityLabel("删除选中的提醒")
                        Button {
                            if let selection { edit(selection) }
                        } label: {
                            Image(systemName: "pencil").frame(width: 24, height: 20)
                        }
                        .disabled(selection == nil)
                        .help("编辑选中的提醒")
                        .accessibilityLabel("编辑选中的提醒")
                    }
                    .buttonStyle(.borderless)
                }
            } footer: {
                Text("到点在桌面角色旁冒个气泡；双击一条，或选中后按 ↩ 可以修改")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            WorkScheduleSection(holidays: holidays)
        }
        .confirmationDialog(removingTitle,
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { id in
            Button("删除提醒", role: .destructive) { remove(id) }
            Button("取消", role: .cancel) {}
        }
    }

    private var removingTitle: String {
        let title = reminders.first { $0.id == removing }?.title ?? ""
        return title.isEmpty ? "删除这条提醒？" : "删除「\(title)」？"
    }

    private var list: some View {
        ScrollViewReader { proxy in
            List(selection: $selection) {
                ForEach(reminders) { reminder in
                    DailyReminderRow(reminder: binding(reminder.id), holidays: holidays.calendar,
                                     schedule: WorkSchedule.decode(savedSchedule))
                        .id(reminder.id)
                        .popover(isPresented: editorShown(reminder.id), arrowEdge: .trailing) {
                            DailyReminderEditor(reminder: binding(reminder.id), schedule: WorkSchedule.decode(savedSchedule),
                                                done: { finishEditing(reminder.id) },
                                                remove: { askToRemove(reminder.id) })
                        }
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(height: Self.rowHeight * CGFloat(min(max(reminders.count, Self.minimumRows), Self.maximumRows)) + 4)
            .onKeyPress(.return) {
                guard let selection, editing == nil else { return .ignored }
                edit(selection)
                return .handled
            }
            .contextMenu(forSelectionType: UUID.self) { ids in
                if let id = ids.first {
                    Button("编辑…") { edit(id) }
                    Button("删除…") { removing = id }
                }
            } primaryAction: { ids in
                if let id = ids.first { edit(id) }
            }
            .onDeleteCommand { removing = selection }
            .onChange(of: selection) { _, id in
                if let id { proxy.scrollTo(id) }
            }
            .overlay {
                if reminders.isEmpty {
                    Text("还没有提醒，点下面的 + 添加").foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel("定时提醒")
        }
    }

    private var addMenu: some View {
        Menu {
            ForEach(DailyReminder.presets, id: \.title) { preset in
                Button(presetTitle(preset)) { add(preset) }
            }
            Divider()
            ForEach(DailyReminder.presetsInDay, id: \.title) { preset in
                Button(presetTitle(preset)) { add(preset) }
            }
            Divider()
            Button("自定义…") { add(DailyReminder(title: "", hour: 9, minute: 0)) }
        } label: {
            Image(systemName: "plus")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .frame(width: 24, height: 20)
        .help("添加提醒")
        .accessibilityLabel("添加提醒")
    }

    /// "11:00  该点外卖了", "坐太久了，起来活动一下（上班时间每 45 分钟）".
    private func presetTitle(_ preset: DailyReminder) -> String {
        guard let every = preset.every else { return "\(preset.timeText)  \(preset.title)" }
        return "\(preset.title)（上班时间每 \(every.minutes) 分钟）"
    }

    /// A copy with an id of its own, so the same preset can be added twice. A custom one
    /// opens its editor right away.
    private func add(_ template: DailyReminder) {
        let reminder = template.copy()
        update { $0.append(reminder) }
        selection = reminder.id
        if template.title.isEmpty {
            original = nil
            editing = reminder.id
        }
    }

    private func edit(_ id: UUID) {
        selection = id
        original = reminders.first { $0.id == id }
        editing = id
    }

    /// A reminder left without words never goes off: a new one is dropped rather than
    /// kept as a blank row, one that had words gets them back.
    private func finishEditing(_ id: UUID) {
        editing = nil
        guard let reminder = reminders.first(where: { $0.id == id }) else { return }
        if let kept = reminder.finishedEditing(original: original) {
            if kept != reminder { binding(id).wrappedValue = kept }
        } else {
            remove(id)
        }
    }

    /// The editor's 删除 asks first, as the list's does, once the editor is closed; a new
    /// one still blank has nothing to lose and is simply gone.
    private func askToRemove(_ id: UUID) {
        finishEditing(id)
        guard reminders.contains(where: { $0.id == id }) else { return }
        // After the popover has gone, so the two do not present at once.
        Task { @MainActor in removing = id }
    }

    private func remove(_ id: UUID) {
        update { $0.removeAll { $0.id == id } }
        if selection == id { selection = nil }
        if editing == id { editing = nil }
    }

    private func editorShown(_ id: UUID) -> Binding<Bool> {
        Binding {
            editing == id
        } set: { shown in
            if !shown && editing == id { finishEditing(id) }
        }
    }

    private func update(_ change: (inout [DailyReminder]) -> Void) {
        var list = reminders
        change(&list)
        if let data = try? JSONEncoder().encode(list) { saved = data }
    }

    /// A row may still read its reminder for a moment after it is deleted.
    private func binding(_ id: UUID) -> Binding<DailyReminder> {
        Binding {
            reminders.first { $0.id == id } ?? DailyReminder(id: id, title: "", hour: 0, minute: 0)
        } set: { edited in
            update { list in
                if let index = list.firstIndex(where: { $0.id == id }) { list[index] = edited }
            }
        }
    }
}

/// Two lines to read at a glance: when and what, then which days and when next; only
/// the switch is edited here.
private struct DailyReminderRow: View {
    @Binding var reminder: DailyReminder
    let holidays: HolidayCalendar
    let schedule: WorkSchedule

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(reminder.spanText(schedule)).monospacedDigit()
                    Text(reminder.title.isEmpty ? "未命名" : reminder.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .foregroundStyle(reminder.isLive ? .primary : .secondary)
                // "下一次" moves on as the day goes by.
                TimelineView(.everyMinute) { context in
                    Text(detail(now: context.date))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Toggle("开启", isOn: $reminder.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel("开启：\(reminder.title)")
        }
    }

    /// "工作日 · 下一次 明天 11:00"; a day that has passed says so.
    private func detail(now: Date) -> String {
        let schedule = reminder.scheduleText(now: now)
        if let next = reminder.next(after: now, holidays: holidays) {
            return "\(schedule) · 下一次 \(DailyReminder.nextText(next, now: now))"
        }
        return reminder.repeats == .once && reminder.isLive ? "\(schedule) · 已过" : schedule
    }
}

/// The popover a row opens: the words, which days, the time or the span and how often,
/// and a way to delete it.
private struct DailyReminderEditor: View {
    @Binding var reminder: DailyReminder
    /// What 跟随作息 means today.
    let schedule: WorkSchedule
    let done: () -> Void
    let remove: () -> Void

    @FocusState private var titleFocused: Bool

    /// The pickers work on dates; only the hour and minute are kept.
    private func time(_ hour: WritableKeyPath<DailyReminder, Int>,
                      _ minute: WritableKeyPath<DailyReminder, Int>) -> Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: reminder[keyPath: hour], minute: reminder[keyPath: minute],
                                  second: 0, of: Date()) ?? Date()
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            reminder[keyPath: hour] = parts.hour ?? 0
            reminder[keyPath: minute] = parts.minute ?? 0
        }
    }

    /// Picking 每周几 or 指定日期 the first time fills in today, or tomorrow once its time has passed.
    private var repeats: Binding<DailyReminder.Repeat> {
        Binding {
            reminder.repeats
        } set: { repeats in
            let now = Date()
            if repeats == .weekly && reminder.weekdays.isEmpty {
                reminder.weekdays = [Calendar.current.component(.weekday, from: now)]
            }
            if repeats == .once && reminder.day == nil {
                let start = Calendar.current.date(bySettingHour: reminder.hour, minute: reminder.minute,
                                                  second: 0, of: now) ?? now
                let day = start > now ? now : Calendar.current.date(byAdding: .day, value: 1, to: now) ?? now
                reminder.day = DailyReminder.Day(day)
            }
            reminder.repeats = repeats
        }
    }

    private var day: Binding<Date> {
        Binding {
            reminder.day?.date() ?? Date()
        } set: { date in
            reminder.day = DailyReminder.Day(date)
        }
    }

    /// The last day picked stays picked: no day at all would never go off.
    private func weekday(_ weekday: Int) -> Binding<Bool> {
        Binding {
            reminder.weekdays.contains(weekday)
        } set: { on in
            if on { reminder.weekdays.insert(weekday) } else { reminder.weekdays.remove(weekday) }
        }
    }

    /// Every so often starts as every hour.
    private var repeatsInDay: Binding<Bool> {
        Binding {
            reminder.every != nil
        } set: { on in
            reminder.every = on ? DailyReminder.Every(minutes: 60) : nil
        }
    }

    private var minutes: Binding<Int> {
        Binding {
            reminder.every?.minutes ?? 60
        } set: { minutes in
            reminder.every?.minutes = minutes
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Form {
                TextField("提醒什么", text: $reminder.title, prompt: Text("比如：下班记得打卡"))
                    .focused($titleFocused)
                    .onSubmit(done)
                Picker("重复", selection: repeats) {
                    ForEach(DailyReminder.Repeat.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                if reminder.repeats == .weekly {
                    LabeledContent("星期") {
                        HStack(spacing: 4) {
                            ForEach(DailyReminder.weekOrder, id: \.self) { day in
                                Toggle(DailyReminder.weekdayName(day), isOn: weekday(day))
                                    .toggleStyle(.button)
                                    .disabled(reminder.weekdays == [day])
                                    .accessibilityLabel("周" + DailyReminder.weekdayName(day))
                            }
                        }
                    }
                }
                if reminder.repeats == .once {
                    DatePicker("日期", selection: day, displayedComponents: .date)
                        .datePickerStyle(.field)
                }
                Picker("时间", selection: repeatsInDay) {
                    Text("固定时间").tag(false)
                    Text("每隔一段时间").tag(true)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                if reminder.every == nil {
                    DatePicker("几点", selection: time(\.hour, \.minute), displayedComponents: .hourAndMinute)
                        .datePickerStyle(.field)
                } else {
                    Picker("每隔", selection: minutes) {
                        ForEach(DailyReminder.Every.choices, id: \.self) { Text("\(String($0)) 分钟").tag($0) }
                    }
                    .fixedSize()
                    Text(schedule.lunchOn
                         ? "上班时间（\(schedule.hoursText)）里，在电脑前每坐满这么久提醒一次，午休不提醒。不响，过一会儿自己收起"
                         : "上班时间（\(schedule.hoursText)）里，在电脑前每坐满这么久提醒一次。不响，过一会儿自己收起")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.columns)
            HStack {
                Button("删除", role: .destructive, action: remove)
                Spacer()
                Button("完成", action: done)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 360)
        .onAppear {
            if reminder.title.isEmpty { titleFocused = true }
        }
    }
}
