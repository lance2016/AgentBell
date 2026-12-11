import BellCore
import SwiftUI

/// The system message one person gets in one kind of chat, as small talk would send it
/// now, and the tools that go with it. Read only: it shows how the pieces of 提示词和工具
/// add up, and why someone does or does not get a tool.
struct ChatPromptPreview: View {
    let feishu: FeishuChannel

    @Environment(\.dismiss) private var dismiss
    @State private var person: String
    @State private var kind: RemoteMessage.ChatKind = .direct

    init(feishu: FeishuChannel) {
        self.feishu = feishu
        let first = feishu.people.first(where: \.isAdmin) ?? feishu.people.first
        _person = State(initialValue: first?.id ?? "")
    }

    var body: some View {
        let offer = feishu.chatOffer(for: person, in: kind)
        SettingsSheet(title: "发给模型的完整内容", scrolls: true) {
            if feishu.people.isEmpty {
                Section {
                    Text("名单里还没有人").foregroundStyle(.secondary)
                }
            } else {
                Section {
                    Picker("谁在问", selection: $person) {
                        ForEach(feishu.people) { Text(Self.label(of: $0)).tag($0.id) }
                    }
                    Picker("在哪问", selection: $kind) {
                        Text("私聊").tag(RemoteMessage.ChatKind.direct)
                        Text("群聊").tag(RemoteMessage.ChatKind.group)
                    }
                    .pickerStyle(.segmented)
                    LabeledContent {
                        EmptyView()
                    } label: {
                        Text("给的工具")
                        Text(offer.isEmpty ? "没有" : (offer.tools.map(\.title) + offer.custom.map(\.title)).joined(separator: "、"))
                    }
                }
                Section {
                    Text(feishu.chat.systemPrompt(offer: offer))
                        .font(.callout)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } header: {
                    Text("system 消息")
                } footer: {
                    SheetNote("后面是这个聊天最近几轮，再是这条消息；工具的描述和参数另外随请求发")
                }
            }
        } buttons: {
            Spacer()
            Button("完成") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .frame(height: 560)
    }

    private static func label(of person: FeishuChannel.Person) -> String {
        let name = person.name.isEmpty ? "…\(person.id.suffix(6))" : person.name
        return person.isAdmin ? "\(name) · 管理员" : name
    }
}
