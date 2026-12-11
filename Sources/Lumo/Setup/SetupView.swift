import AppKit
import BellCore
import BellUI
import SwiftUI

/// One page, not a wizard: the steps do not depend on each other and can be done in
/// any order. Each row is a lamp, what it is for, and the one action that turns it on
/// (UI_DESIGN.md §6.1).
struct SetupView: View {
    let model: SetupModel
    let finish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let width: CGFloat = 520
    private static let edge: CGFloat = 28

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            VStack(alignment: .leading, spacing: 16) {
                let required = model.steps.filter(\.isRequired)
                let recommended = model.steps.filter { !$0.isRequired }
                let titled = !required.isEmpty && !recommended.isEmpty
                if !required.isEmpty { group(titled ? "必需" : nil, required) }
                if !recommended.isEmpty { group(titled ? "建议打开" : nil, recommended) }
            }
            footer
        }
        .padding(.horizontal, Self.edge)
        // The title bar is see-through; the content starts under the traffic lights.
        .padding(.top, 40)
        .padding(.bottom, 24)
        .frame(width: Self.width)
        .background(BellLayout.contentFill)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            if showsMascot, let artwork = DesktopMascotArtwork.bundled {
                DesktopMascotDrawing(artwork: artwork, appearance: model.allDone ? .completed : .idle,
                                     size: 64, animates: !reduceMotion)
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 20, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// LUMI greets a new user; an update gets straight to what changed.
    private var showsMascot: Bool {
        if case .update = model.mode { return false }
        return true
    }

    private var title: String {
        switch model.mode {
        case .welcome: model.allDone ? "都开好了" : "开始前，先打开几个开关"
        case .manual: model.allDone ? "都开好了" : "\(AppBrand.displayName) 用到的开关"
        case .update(let knowsBefore):
            model.allDone ? "都好了" : knowsBefore ? "更新后，这几项需要重新打开" : "还有几项没打开"
        }
    }

    private var subtitle: String {
        if model.allDone {
            return Entry.menuBar
                ? "有会话等你时，菜单栏的灯会变成琥珀色"
                : "有会话等你时，桌面上的 \(DesktopMascot.name) 会提醒你"
        }
        switch model.mode {
        case .welcome, .manual:
            return "\(AppBrand.displayName) 靠这些知道哪个会话在等你，带你回到那个终端"
        case .update(let knowsBefore):
            return knowsBefore
                ? "更新前它们是开着的。macOS 没认出新版本时会这样，重新打开一次就好"
                : "打开后，\(AppBrand.displayName) 能提醒你，带你回到会话所在的分屏"
        }
    }

    // MARK: - Steps

    private func group(_ name: String?, _ steps: [SetupStep]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let name {
                Text(name)
                    .font(.rowMeta)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
            VStack(spacing: 0) {
                ForEach(Array(steps.enumerated()), id: \.element) { offset, step in
                    if offset > 0 {
                        Divider().padding(.leading, 36)
                    }
                    row(step, wave: model.steps.firstIndex(of: step) ?? 0)
                }
            }
            .background(BellLayout.cardFill, in: RoundedRectangle(cornerRadius: BellLayout.groupRadius))
            .overlay {
                RoundedRectangle(cornerRadius: BellLayout.groupRadius)
                    .strokeBorder(BellLayout.hairline.opacity(0.6), lineWidth: 0.5)
            }
        }
    }

    private func row(_ step: SetupStep, wave: Int) -> some View {
        HStack(alignment: .center, spacing: 12) {
            lamp(step, wave: wave)
            VStack(alignment: .leading, spacing: 2) {
                Text(rowTitle(step)).font(.rowTitle)
                Text(purpose(step))
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                if let note = note(step) {
                    Text(note.text)
                        .font(.rowDetail)
                        .foregroundStyle(note.isProblem ? AnyShapeStyle(Color.bellRed) : AnyShapeStyle(.tertiary))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(model.done.contains(step) ? "已完成" : "未完成")
            Spacer(minLength: 12)
            action(step)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
    }

    /// The lamps light up one after another when the last step goes on: the one moment
    /// of motion in the window, and none with reduced motion.
    private func lamp(_ step: SetupStep, wave: Int) -> some View {
        LampView(kind: lampKind(step))
            .frame(width: 12)
            .phaseAnimator(reduceMotion ? [1.0] : [1.0, 1.6], trigger: model.celebrations) { lamp, scale in
                lamp.scaleEffect(scale)
            } animation: { scale in
                scale > 1 ? .easeOut(duration: 0.14).delay(Double(wave) * 0.08) : .easeIn(duration: 0.2)
            }
    }

    private func lampKind(_ step: SetupStep) -> LampKind {
        if model.done.contains(step) { return .completed }
        if model.waiting.contains(step) { return .waiting }
        return isRefused(step) ? .failed : .faint
    }

    private func isRefused(_ step: SetupStep) -> Bool {
        switch step {
        case .claude: model.store.claude == .notFound
        case .hooks: model.store.hooks.problem != nil || model.store.hooks.listenerProblem != nil
        case .notifications: model.store.notifier.permission == .denied
        case .terminalControl: model.automation == .denied
        case .accessibility: false
        }
    }

    private func rowTitle(_ step: SetupStep) -> String {
        switch step {
        case .claude: "找到 claude"
        case .hooks: "连接 Claude Code"
        case .notifications: "通知"
        case .terminalControl: "控制 \(model.terminal.title)"
        case .accessibility: "辅助功能"
        }
    }

    private func purpose(_ step: SetupStep) -> String {
        switch step {
        case .claude: "\(AppBrand.displayName) 用它列出正在跑的会话"
        case .hooks: "会话停下来等你时，\(AppBrand.displayName) 马上知道"
        case .notifications: "等你确认、出错或做完时提醒你，点一下回到那个终端"
        case .terminalControl: "跳回会话所在的窗口和标签页"
        case .accessibility: "跳回后用一圈边框标出是哪个分屏"
        }
    }

    /// A second line when there is something to know before acting.
    private func note(_ step: SetupStep) -> (text: String, isProblem: Bool)? {
        guard !model.done.contains(step) else { return nil }
        let store = model.store
        switch step {
        case .claude:
            return store.claude == .notFound ? ("找不到 claude，请选择它的位置", true) : nil
        case .hooks:
            if let problem = store.hooks.problem ?? store.hooks.listenerProblem { return (problem, true) }
            return ("会在 ~/.claude/settings.json 里加几条钩子", false)
        case .notifications:
            switch store.notifier.permission {
            case .denied: return ("已被 macOS 阻止，在系统设置里打开", false)
            case .allowed: return ("已允许，但横幅和通知中心都关着，通知不会出现。在系统设置里打开一项", false)
            case .notAsked, .unknown: return nil
            }
        case .terminalControl:
            switch model.automation {
            case .targetNotRunning: return ("\(model.terminal.title) 打开后才能询问", false)
            case .denied: return ("已被 macOS 阻止，在系统设置的「自动化」里打开", false)
            case .allowed, .notAsked: return nil
            }
        case .accessibility:
            // A list that still holds the copy before an update shows the switch on, yet
            // macOS does not apply it to this one.
            let stale = model.waiting.contains(.accessibility) || model.mode != .welcome
            return stale ? ("在列表里打开 \(AppBrand.displayName)。已经开着却没生效，就关掉再打开一次", false) : nil
        }
    }

    @ViewBuilder private func action(_ step: SetupStep) -> some View {
        if model.done.contains(step) {
            Text(step == .claude ? "已找到" : step == .hooks ? "已连接" : "已允许")
                .font(.rowDetail)
                .foregroundStyle(.secondary)
        } else {
            switch step {
            case .claude:
                if model.store.claude == .locating {
                    ProgressView().controlSize(.small)
                } else {
                    Button("选择…") { model.chooseClaude() }
                }
            case .hooks:
                Button(model.store.hooks.connection == .notConnected ? "连接" : "重新连接") { model.connectHooks() }
            case .notifications:
                switch model.store.notifier.permission {
                case .notAsked: Button(SettingsAction.allowNotifications) { Task { await model.allowNotifications() } }
                case .denied, .allowed: Button(SettingsAction.openSystemSettings) { model.openNotificationSettings() }
                case .unknown: ProgressView().controlSize(.small)
                }
            case .terminalControl:
                switch model.automation {
                case .targetNotRunning: Button("打开 \(model.terminal.title)") { model.openTerminal() }
                case .notAsked: Button("允许") { Task { await model.allowTerminalControl() } }
                case .denied, .allowed: Button(SettingsAction.openSystemSettings) { model.openAutomationSettings() }
                }
            case .accessibility:
                Button(SettingsAction.openSystemSettings) { model.openAccessibilitySettings() }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 12) {
            let tries = model.allDone && model.canTryJump
            // The note gives way to 试一下: once everything is on it says nothing new.
            if !tries {
                Text(footnote)
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if tries {
                Button("在 \(model.terminal.title) 里试一下") { model.tryJump() }
                    .help("切到 \(model.terminal.title)，在当前分屏上画一圈边框")
            }
            finishButton
        }
        .controlSize(.large)
    }

    @ViewBuilder private var finishButton: some View {
        if model.mode == .welcome {
            // A way out before the required steps are on; the window comes back next launch.
            if !model.canFinish {
                Button("稍后设置", action: finish)
                    .keyboardShortcut(.cancelAction)
                    .help("下次打开 \(AppBrand.displayName) 时还会出现")
            }
            Button("开始使用", action: finish)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canFinish)
        } else if model.allDone {
            Button("完成", action: finish)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        } else {
            Button("以后再说", action: finish)
                .keyboardShortcut(.cancelAction)
        }
    }

    private var footnote: String {
        guard model.mode == .welcome, !model.canFinish else { return "以后在「设置 › 权限」里也能改" }
        let needs = model.done.contains(.claude) ? "连接 Claude Code" : "找到 claude、连接 Claude Code"
        return "\(needs)后才能开始使用。稍后设置的话，下次打开还会出现这一页"
    }
}
