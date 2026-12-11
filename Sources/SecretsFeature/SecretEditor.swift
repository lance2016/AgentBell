import BellUI
import KeyVaultCore
import KeyVaultStore
import SwiftUI

struct SecretEditor: View {
    let vault: VaultSession
    let close: () -> Void

    @State private var draft: SecretEntry
    @State private var tagsText: String
    @State private var baseURL: String
    @State private var showsValue = false
    @State private var problem: String?

    init(vault: VaultSession, entry: SecretEntry, close: @escaping () -> Void) {
        self.vault = vault
        self.close = close
        _draft = State(initialValue: entry)
        _tagsText = State(initialValue: entry.tags.joined(separator: ", "))
        _baseURL = State(initialValue: entry.baseURL ?? "")
        _showsValue = State(initialValue: entry.value.isEmpty)
    }

    private var isEditing: Bool { vault.entries.contains { $0.id == draft.id } }
    private var detected: SecretProvider? { SecretProvider.detect(value: draft.value.trimmingCharacters(in: .whitespacesAndNewlines)) }

    private var candidate: SecretEntry {
        var entry = draft
        entry.tags = tagsText.split(whereSeparator: { $0 == "," || $0 == "，" }).map(String.init)
        entry.baseURL = baseURL
        return entry
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("名称", text: $draft.name, prompt: Text("例如 OpenAI 个人"))
                    HStack {
                        Group {
                            if showsValue {
                                TextField("值", text: $draft.value, prompt: Text("粘贴 key"))
                            } else {
                                SecureField("值", text: $draft.value)
                            }
                        }
                        .font(.toolCode)
                        Button(showsValue ? "隐藏" : "显示", systemImage: showsValue ? "eye.slash" : "eye") {
                            showsValue.toggle()
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                    Picker("提供方", selection: $draft.provider) {
                        Text(detected.map { "自动识别（\($0.name)）" } ?? "自动识别").tag(nil as String?)
                        ForEach(SecretProvider.all) { provider in
                            Text(provider.name).tag(Optional(provider.id))
                        }
                    }
                    TextField("环境变量名", text: $draft.envName,
                              prompt: Text(SecretProvider.find(draft.provider ?? detected?.id)?.envName ?? "API_KEY"))
                        .font(.toolCode)
                }
                Section {
                    TextField("接口地址", text: $baseURL, prompt: Text("可选，代理或自建网关的地址"))
                    TextField("标签", text: $tagsText, prompt: Text("可选，用逗号分隔"))
                    TextField("备注", text: $draft.note, prompt: Text("可选"), axis: .vertical)
                        .lineLimit(2...4)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let problem {
                    Text(problem).font(.caption).foregroundStyle(Color.bellRed).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("取消", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button(isEditing ? "保存" : "添加", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(candidate.validated == nil)
                    .help(candidate.validated == nil ? "填好名称和值；环境变量名只能用字母、数字和下划线" : "")
            }
            .padding(12)
        }
        .frame(width: 480, height: 470)
        // Any typing counts as activity, so the idle lock never closes an editor in use.
        .onChange(of: draft) { _, _ in vault.touch() }
        .onChange(of: tagsText) { _, _ in vault.touch() }
        .onChange(of: baseURL) { _, _ in vault.touch() }
    }

    private func save() {
        do {
            try vault.save(candidate)
            close()
        } catch {
            problem = error.localizedDescription
        }
    }
}
