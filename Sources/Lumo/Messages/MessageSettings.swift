import BellCore
import PeerChat
import SwiftUI

/// What Return does in the chat field, picked in Settings › 消息.
enum ChatSendKey: String, CaseIterable {
    /// ↩ sends; ⇧↩ or ⌥↩ starts a line, as in most chat apps.
    case returnKey = "return"
    /// ⌘↩ sends; ↩ starts a line, for writing longer messages.
    case commandReturn

    enum Action { case send, newline }

    static let `default` = ChatSendKey.returnKey

    /// What a Return press with these modifiers does; nil leaves it to the field.
    func action(for modifiers: EventModifiers) -> Action? {
        let held = modifiers.intersection([.command, .shift, .option, .control])
        switch (self, held) {
        case (_, .command): return .send
        case (.returnKey, []): return .send
        case (_, .shift), (_, .option), (.commandReturn, []): return .newline
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .returnKey: "↩ 发送，⇧↩ 换行"
        case .commandReturn: "⌘↩ 发送，↩ 换行"
        }
    }

    /// The send button's tooltip.
    var sendHelp: String {
        switch self {
        case .returnKey: "发送（↩）"
        case .commandReturn: "发送（⌘↩）"
        }
    }
}

/// The chat's own choices, kept in user defaults.
enum ChatPrefs {
    static let sendKey = "chat.sendKey"
    /// Whether 原图 starts ticked when a picture is picked; defaults to off.
    static let sendsOriginal = "chat.sendsOriginal"

    static var sendsOriginalByDefault: Bool { UserDefaults.standard.bool(forKey: sendsOriginal) }
}

/// Settings › 消息: how a message is sent, what colleagues see of the user, and what
/// reaches the user from them.
struct MessageSettings: View {
    let openNotifications: () -> Void

    @AppStorage(ChatPrefs.sendKey) private var sendKey = ChatSendKey.default
    @AppStorage(ChatPrefs.sendsOriginal) private var sendsOriginal = false
    @AppStorage(PeerExchange.Key.enabled) private var receiving = true
    @AppStorage(PeerExchange.Key.sharesPresence) private var sharesPresence = true
    @AppStorage(PeerExchange.Key.readReceipts) private var readReceipts = true
    @AppStorage(PeerExchange.Key.nudgesEnabled) private var nudgesEnabled = true
    @AppStorage(Notifier.Key.peers) private var notifyPeers = true

    private static let reducedSize = ByteCountFormatter.string(fromByteCount: Int64(ChatImages.reducedBytes),
                                                               countStyle: .memory)

    var body: some View {
        Form {
            Section { SettingsPaneHeader(.messages) }
            Section("发送") {
                // A menu, as every other choice in these panes: radio buttons pushed to the
                // row's end read as two loose lines.
                LabeledContent {
                    Picker("回车键", selection: $sendKey) {
                        ForEach(ChatSendKey.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    Text("回车键")
                    Text("⌥↩ 也能换行。输入法选字时按回车照常选字")
                }
                Toggle(isOn: $sendsOriginal) {
                    Text("图片默认发原图")
                    Text("关着时，长边超过 \(ChatImages.reducedEdge) 像素或大于 \(Self.reducedSize) 的图片先缩小再发，"
                         + "发之前还能改。拍摄地点等信息总会去掉")
                }
            }
            Section {
                Toggle(isOn: $sharesPresence) {
                    Text("让同事看到我在开会或离开")
                    Text("会议模式打开时显示「开会中」，锁屏时显示「暂时离开」。关掉后只显示在线")
                }
                Toggle(isOn: $readReceipts) {
                    Text("告诉同事消息已读")
                    Text("看过同事的消息后，对方那边会显示「已读」。关掉后，同事发来的已读你照样能看到")
                }
            } header: {
                Text("同事看到的")
            } footer: {
                if !receiving {
                    Text("「同事互传」的接收关着，消息收不到也发不出，这几项暂时不起作用")
                }
            }
            .disabled(!receiving)
            Section("收到消息时") {
                Toggle(isOn: $nudgesEnabled) {
                    Text("接收戳一戳")
                    Text("同事在聊天里戳你，或提醒你审查 MR 时，桌面角色会动一下。同一个 MR 半小时内只提醒一次")
                }
                .disabled(!receiving)
                LabeledContent {
                    Button(SettingsAction.showNotifications, action: openNotifications)
                } label: {
                    Text("新消息通知")
                    Text(notifyPeers ? "已开启，在「通知」里和其他通知一起管理" : "已关闭，同事发来消息时不会通知你")
                }
            }
        }
    }
}
