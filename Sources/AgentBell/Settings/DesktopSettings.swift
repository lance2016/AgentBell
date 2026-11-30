import SwiftUI

/// Settings › 外观: where AgentBell shows up, how the panel is laid out, and the desktop role.
struct DesktopSettings: View {
    @AppStorage(PanelStyle.key) private var style = PanelStyle.list
    @AppStorage(Entry.menuBarKey) private var menuBarIcon = true
    @AppStorage(Entry.desktopKey) private var desktopIcon = true
    @AppStorage(Entry.desktopSizeKey) private var desktopSize = Entry.defaultDesktopSize
    @AppStorage(Entry.desktopRoleKey) private var desktopRole = Entry.defaultDesktopRole
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedStatus = DesktopMascotAppearance.idle
    @State private var selectedInteraction = MascotInteraction.meeting
    @State private var showsInteractions = false

    var body: some View {
        Form {
            // Side by side, since at least one must stay on: a greyed-out toggle has its
            // reason right next to it.
            Section("显示在") {
                Toggle(isOn: $menuBarIcon) {
                    Text("菜单栏")
                    if menuBarIcon && !desktopIcon {
                        Text("菜单栏和桌面至少保留一个")
                    }
                }
                .disabled(menuBarIcon && !desktopIcon)
                Toggle(isOn: $desktopIcon) {
                    Text("桌面")
                    Text(desktopIcon && !menuBarIcon ? "菜单栏和桌面至少保留一个" : "拖到屏幕左右边缘可贴边，点一下打开会话窗口")
                }
                .disabled(desktopIcon && !menuBarIcon)
            }
            Section("面板") {
                LabeledContent {
                    Picker("排列方式", selection: $style) {
                        ForEach(PanelStyle.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                } label: {
                    Text("排列方式")
                    Text("列表按项目一列看完；侧栏左边选项目，右边看会话")
                }
            }
            // Only with the desktop icon on: the role and its guide are what it shows.
            if desktopIcon {
                Section("桌面角色") {
                    let roles = DesktopMascotArtwork.availableRoles
                    if roles.count > 1 {
                        Picker("桌面角色", selection: $desktopRole) {
                            ForEach(roles) { role in
                                Text(role.title).tag(role)
                            }
                        }
                    }
                    desktopSizeRow
                }

                if let artwork = DesktopMascotArtwork.bundled(for: desktopRole) {
                    Section("角色图鉴") {
                        VStack(alignment: .leading, spacing: 12) {
                            Picker("预览类型", selection: $showsInteractions) {
                                Text("任务状态").tag(false)
                                Text("小互动").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            if showsInteractions {
                                interactionGuide(artwork)
                            } else {
                                statusGuide(artwork)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            }
        }
    }

    private func statusGuide(_ artwork: DesktopMascotArtwork) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                DesktopMascotDrawing(artwork: artwork, appearance: selectedStatus, size: 116, animates: !reduceMotion)
                    .id(selectedStatus)
                guideDescription(selectedStatus.title, selectedStatus.explanation)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 8)], spacing: 8) {
                ForEach(DesktopMascotAppearance.allCases) { appearance in
                    guideTile(appearance.title, selected: selectedStatus == appearance) {
                        selectedStatus = appearance
                    } icon: {
                        DesktopMascotDrawing(artwork: artwork, appearance: appearance, size: 38)
                            .frame(height: tileIconHeight)
                    }
                }
            }
        }
    }

    private func interactionGuide(_ artwork: DesktopMascotArtwork) -> some View {
        let interactions = MascotInteraction.available(for: desktopRole)
        let selection = interactions.contains(selectedInteraction) ? selectedInteraction : .meeting
        return VStack(alignment: .leading, spacing: 12) {
            MascotInteractionPreview(artwork: artwork, role: desktopRole, interaction: selection)
                .id(selection)
                .id(desktopRole)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 8)], spacing: 8) {
                ForEach(interactions) { interaction in
                    guideTile(interaction.title, selected: selection == interaction) {
                        selectedInteraction = interaction
                    } icon: {
                        Image(systemName: interaction.symbol).font(.system(size: 17)).frame(height: tileIconHeight)
                    }
                }
            }
        }
    }

    private func guideTile<Icon: View>(
        _ title: String, selected: Bool, action: @escaping () -> Void, @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                icon().accessibilityHidden(true)
                Text(title).font(.caption.weight(selected ? .semibold : .regular))
            }
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            // Only the picked tile gets a surface; the section is already the card.
            .background(selected ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// Status tiles and interaction tiles share it, so switching guides keeps the height.
    private let tileIconHeight: CGFloat = 38

    private var desktopSizeRow: some View {
        LabeledContent("角色大小") {
            Picker("角色大小", selection: Binding(
                get: { DesktopMascotSize(storedPoints: desktopSize) },
                set: { desktopSize = $0.rawValue }
            )) {
                ForEach(DesktopMascotSize.allCases, id: \.self) { size in
                    Text(size.title).tag(size)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 150)
        }
    }
}

private func guideDescription(_ title: String, _ explanation: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.headline)
        Text(explanation).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
}

private struct MascotInteractionPreview: View {
    let artwork: DesktopMascotArtwork
    let role: DesktopMascotRole
    let interaction: MascotInteraction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var replay = 0
    @State private var landings = 0
    @State private var dizzies = 0
    @State private var screen = TerminalScreen.normal
    @State private var tilt = 0.0
    @State private var tucked = true

    var body: some View {
        HStack(spacing: 16) {
            if interaction == .peek {
                ZStack(alignment: .leading) {
                    Color.primary.opacity(0.035)
                    mascot.offset(x: tucked ? -60 : 0)
                    Rectangle()
                        .fill(Color.primary.opacity(0.20))
                        .frame(width: 1)
                        .padding(.vertical, 8)
                }
                .frame(width: 116, height: 116)
                .clipShape(.rect(cornerRadius: 10))
                .onHover { inside in
                    if reduceMotion { tucked = !inside }
                    else { withAnimation(.easeInOut(duration: 0.18)) { tucked = !inside } }
                }
                .accessibilityHidden(true)
            } else {
                mascot
            }

            VStack(alignment: .leading, spacing: 8) {
                guideDescription(interaction.title, interaction.explanation(for: role))
                if interaction == .peek {
                    Button(tucked ? "试试探头" : "收回去") {
                        if reduceMotion { tucked.toggle() }
                        else { withAnimation(.easeInOut(duration: 0.18)) { tucked.toggle() } }
                    }
                    .controlSize(.small)
                } else if !reduceMotion {
                    Button(interaction == .meeting ? "点点头" : "重播", systemImage: "play") { replay += 1 }
                        .controlSize(.small)
                }
            }
        }
        .task(id: PreviewPlayback(replay: replay, reduceMotion: reduceMotion)) {
            guard interaction != .peek else { return }
            tilt = 0
            screen = .normal
            guard !reduceMotion else {
                screen = switch interaction {
                case .sleep: .sleeping
                case .meeting: .meeting
                case .drag: role == .terminal ? .dizzy : .normal
                case .peek: .normal
                }
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(180))
                switch interaction {
                case .peek:
                    return
                case .drag:
                    let angles = role == .terminal ? [6.0, -6, 6, -6] : [5.0, 3.0]
                    for angle in angles {
                        withAnimation(.easeOut(duration: 0.1)) { tilt = angle }
                        try await Task.sleep(for: .milliseconds(110))
                    }
                    withAnimation(MascotMotion.settle) { tilt = 0 }
                    guard role == .terminal else { return }
                    landings += 1
                    dizzies += 1
                    screen = .dizzy
                    try await Task.sleep(for: TerminalScreen.dizzyDuration)
                    screen = .normal
                case .sleep:
                    screen = .sleeping
                    try await Task.sleep(for: .milliseconds(1500))
                    landings += 1
                    screen = .waking
                    try await Task.sleep(for: .milliseconds(180))
                    screen = .normal
                case .meeting:
                    screen = .meeting
                }
            } catch { }
        }
    }

    private var mascot: some View {
        DesktopMascotDrawing(
            artwork: artwork, appearance: .idle, size: 116, openEyes: screen == .normal,
            terminalScreen: screen, terminalTucked: interaction == .peek && tucked,
            fruitTilt: -tilt * 0.75 + (screen == .sleeping && !reduceMotion ? TerminalScreen.sleepingDroop : 0),
            inMeeting: interaction == .meeting
        )
        .rotationEffect(.degrees(tilt))
        .modifier(TerminalLanding(trigger: landings, enabled: !reduceMotion))
        .modifier(TerminalDizzySway(trigger: dizzies, enabled: !reduceMotion))
        .modifier(MeetingNod(enabled: screen == .meeting && !reduceMotion, size: 116))
        .id(interaction == .meeting ? replay : 0)
    }

    private struct PreviewPlayback: Equatable {
        let replay: Int
        let reduceMotion: Bool
    }
}
