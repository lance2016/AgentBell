import BellCore
import BellUI
import SwiftUI

/// The small-talk model: API type, base address, model and key, edited together, with
/// 测试连接 against what is typed before anything is saved. The key field starts empty: a
/// saved key is never read back into the UI, and leaving it empty keeps it.
struct ChatEndpointEditor: View {
    let chat: FeishuChat

    @Environment(\.dismiss) private var dismiss
    @State private var api: ChatAPI
    @State private var address: String
    @State private var model: String
    @State private var key = ""
    @State private var testing = false
    @State private var result: FeishuChat.TestResult?
    @State private var error: String?

    init(chat: FeishuChat) {
        self.chat = chat
        _api = State(initialValue: chat.api.isSupported ? chat.api : .chatCompletions)
        _address = State(initialValue: chat.address)
        _model = State(initialValue: chat.model)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("闲聊模型接口").font(.headline).padding(.top, 16)
            Form {
                Section {
                    Picker("接口类型", selection: $api) {
                        ForEach(ChatAPI.allCases) { api in
                            Text(api.isSupported ? api.title : "\(api.title)（暂不支持）")
                                .tag(api)
                                .disabled(!api.isSupported)
                        }
                    }
                    TextField("接口地址", text: $address, prompt: Text("https://api.example.com/v1"))
                    TextField("模型", text: $model, prompt: Text("模型名称"))
                    SecureField("API Key", text: $key, prompt: Text(chat.hasKey ? "已保存，留空不修改" : "必填"))
                } footer: {
                    addressNote
                }
                if testing || result != nil {
                    Section { resultRow }
                }
                if let error {
                    Section { InlineError(error) }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Button("测试连接") { Task { await test() } }
                    .disabled(!canSend || testing)
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") { save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSend)
            }
            .padding(16)
        }
        .frame(width: SettingsWindowController.minContentWidth)
        // A result belongs to the values it was tested with.
        .onChange(of: [api.rawValue, address, model, key]) { result = nil }
    }

    private var endpoint: ChatEndpoint? {
        api.isSupported ? ChatEndpoint(api: api, address: address, model: model) : nil
    }

    private var canSend: Bool {
        endpoint != nil && (chat.hasKey || !key.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    /// The full address the request goes to, so the joined path can be checked by eye.
    @ViewBuilder private var addressNote: some View {
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        Group {
            if let url = ChatEndpoint(api: api, address: address, model: model.isEmpty ? "-" : model)?.url {
                VStack(alignment: .leading, spacing: 2) {
                    Text("请求发到 \(Text(url.absoluteString).monospaced().foregroundStyle(.primary))")
                    Text("API Key 只存在本机钥匙串，不写进配置文件和日志")
                }
                .foregroundStyle(.secondary)
            } else if !trimmed.isEmpty {
                Text("地址要以 http:// 或 https:// 开头，不带问号后面的参数").foregroundStyle(Color.bellRed)
            } else {
                Text("填到版本号为止，比如 …/v1，会自动接上 /\(api.path)").foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var resultRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            LampView(kind: testing ? .working : result?.ok == true ? .completed : .failed)
            VStack(alignment: .leading, spacing: 2) {
                Text(testing ? "正在测试…" : result?.title ?? "")
                if !testing, let result {
                    Text(result.detail)
                        .font(.rowDetail)
                        .foregroundStyle(result.ok ? Color.secondary : Color.bellRed)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func test() async {
        guard let endpoint else { return }
        testing = true
        result = nil
        let outcome = await chat.test(endpoint, key: key)
        testing = false
        result = outcome
    }

    private func save() {
        guard let endpoint else { return }
        do {
            try chat.save(endpoint, key: key)
            key = ""
            dismiss()
        } catch {
            self.error = "没能存入钥匙串：\(FeishuChat.describe(error))"
        }
    }
}
