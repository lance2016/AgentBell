import BellCore
import SwiftUI

/// Settings › 外观: where AgentBell shows up, how the panel is laid out, and the desktop role.
struct DesktopSettings: View {
    @AppStorage(PanelStyle.key) private var style = PanelStyle.defaultStyle
    @AppStorage(PanelGlass.key) private var glass = true
    @AppStorage(Entry.menuBarKey) private var menuBarIcon = true
    @AppStorage(Entry.desktopKey) private var desktopIcon = true
    @AppStorage(Entry.desktopSizeKey) private var desktopSize = Entry.defaultDesktopSize
    @AppStorage(Entry.desktopRoleKey) private var desktopRole = Entry.defaultDesktopRole
    @AppStorage(Entry.hidesOverFullScreenKey) private var hidesOverFullScreen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedStatus = DesktopMascotAppearance.idle
    @State private var selectedInteraction = MascotInteraction.meeting
    @State private var showsInteractions = false
    @State private var showsGuide = false

    var body: some View {
        Form {
            Section { SettingsPaneHeader(.appearance) }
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
                    Text(desktopIcon && !menuBarIcon ? "菜单栏和桌面至少保留一个" : "拖到屏幕左右边缘可贴边，点一下打开工作台")
                }
                .disabled(desktopIcon && !menuBarIcon)
            }
            Section("工作台") {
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
                // macOS 26 and later only: older systems have no Liquid Glass.
                if PanelGlass.isSupported {
                    Toggle(isOn: $glass) {
                        Text("液态玻璃")
                        Text("侧栏浮在窗口上，顶栏的按钮浮在会话列表上；关掉回到平铺的样子。只影响工作台窗口")
                    }
                    .disabled(style != .sidebar)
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
                    Toggle(isOn: $hidesOverFullScreen) {
                        Text("其他应用全屏时隐藏")
                        Text("只管全屏：别的应用进入全屏时，角色和气泡不显示，系统通知照常发。窗口模式下共享屏幕仍会露出来，可以开会议模式，或关掉「通知里显示具体内容」")
                    }
                    if DesktopMascotArtwork.bundled(for: desktopRole) != nil {
                        LabeledContent {
                            Button("查看角色图鉴…") { showsGuide = true }
                        } label: {
                            Text("角色图鉴")
                            Text("每种状态和小互动的样子")
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showsGuide) {
            if let artwork = DesktopMascotArtwork.bundled(for: desktopRole) {
                guide(artwork)
            }
        }
    }

    /// Not a setting: shown on request, so the pane stays about what can be changed.
    private func guide(_ artwork: DesktopMascotArtwork) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("角色图鉴").font(.headline)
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
            HStack {
                Spacer()
                Button("完成") { showsGuide = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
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
                    guideTile(interaction.title(for: desktopRole), selected: selection == interaction) {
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
    @State private var previewPointer: CGPoint?
    private let previewSize: CGFloat = 116

    private var peekOffset: CGFloat {
        let visible = CGRect(x: 0, y: 0, width: previewSize, height: previewSize)
        let frame = DesktopPlacement.dockedIcon(.left, size: previewSize, y: 0, visible: visible,
                                               expanded: !tucked, needsAttention: false, peeking: role == .terminal)
        return frame.width - previewSize
    }

    private var peekGaze: CGSize {
        guard interaction == .peek, role == .terminal, !reduceMotion else { return .zero }
        let pointer = previewPointer ?? CGPoint(x: previewSize * 0.73, y: previewSize * 0.55)
        guard previewPointer != nil || !tucked else { return .zero }
        let icon = CGRect(x: peekOffset, y: 0, width: previewSize, height: previewSize)
        return DesktopPlacement.mascotGaze(pointer: CGPoint(x: pointer.x, y: previewSize - pointer.y),
                                           icon: icon, tuckedAt: .left)
    }

    var body: some View {
        HStack(spacing: 16) {
            if interaction == .peek {
                ZStack(alignment: .leading) {
                    Color.primary.opacity(0.035)
                    mascot.offset(x: peekOffset)
                    Rectangle()
                        .fill(Color.primary.opacity(0.20))
                        .frame(width: 1)
                        .padding(.vertical, 8)
                }
                .frame(width: previewSize, height: previewSize)
                .clipShape(.rect(cornerRadius: 10))
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        previewPointer = point
                        if role != .terminal { setTucked(false) }
                    case .ended:
                        previewPointer = nil
                        setTucked(true)
                    }
                }
                .task(id: previewPointer != nil) {
                    guard role == .terminal, previewPointer != nil else { return }
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    setTucked(false)
                }
                .accessibilityHidden(true)
            } else {
                mascot
            }

            VStack(alignment: .leading, spacing: 8) {
                guideDescription(interaction.title(for: role), interaction.explanation(for: role))
                if interaction == .peek {
                    Button(tucked ? (role == .terminal ? "试试偷瞄" : "试试探头") : "收回去") { setTucked(!tucked) }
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
                    screen = .drowsy
                    try await Task.sleep(for: .milliseconds(320))
                    screen = .normal
                    try await Task.sleep(for: .milliseconds(280))
                    screen = .sleeping
                    try await Task.sleep(for: .milliseconds(1500))
                    screen = .sleepyPeek
                    try await Task.sleep(for: .milliseconds(300))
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

    private func setTucked(_ value: Bool) {
        guard tucked != value else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { tucked = value }
    }

    private var mascot: some View {
        DesktopMascotDrawing(
            artwork: artwork, appearance: .idle, size: previewSize, animates: !reduceMotion, openEyes: screen == .normal,
            gaze: peekGaze, terminalScreen: screen, tuckedEdge: interaction == .peek && role == .terminal ? .left : nil,
            fruitTilt: reduceMotion ? 0 : -tilt * 0.75 + screen.fruitLean,
            inMeeting: interaction == .meeting
        )
        .rotationEffect(.degrees(tilt))
        .rotationEffect(.degrees(interaction == .peek && role == .terminal && !tucked && !reduceMotion ? 4 : 0),
                        anchor: .bottom)
        .modifier(TerminalLanding(trigger: landings, enabled: !reduceMotion))
        .modifier(TerminalDizzySway(trigger: dizzies, enabled: !reduceMotion))
        .modifier(MeetingNod(enabled: screen == .meeting && !reduceMotion, size: previewSize))
        .id(interaction == .meeting ? replay : 0)
    }

    private struct PreviewPlayback: Equatable {
        let replay: Int
        let reduceMotion: Bool
    }
}
