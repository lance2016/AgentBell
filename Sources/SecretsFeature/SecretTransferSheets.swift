import BellUI
import KeyVaultCore
import KeyVaultStore
import SwiftUI

/// One key offered by an import, before the user picks what to keep.
struct SecretImportRow: Identifiable {
    let id = UUID()
    let entry: SecretEntry
    let location: String
    let likely: Bool
    let saved: Bool
}

struct SecretImportRequest: Identifiable {
    let id = UUID()
    let fileName: String
    let rows: [SecretImportRow]

    @MainActor init(fileName: String, candidates: [ImportCandidate], vault: VaultSession) {
        self.fileName = fileName
        rows = candidates.map {
            SecretImportRow(entry: $0.entry(), location: $0.location, likely: $0.confidence == .high,
                            saved: vault.isSaved(fingerprint: $0.fingerprint))
        }
    }

    @MainActor init(fileName: String, archived: [SecretEntry], vault: VaultSession) {
        self.fileName = fileName
        rows = archived.map {
            SecretImportRow(entry: $0, location: "加密备份", likely: true, saved: vault.isSaved(fingerprint: $0.fingerprint))
        }
    }
}

struct SecretArchiveRequest: Identifiable {
    let id = UUID()
    let fileName: String
    let data: Data
}

struct SecretExportFile {
    let name: String
    let data: Data
    let isPlainText: Bool
}

// MARK: - Import

struct SecretImportSheet: View {
    let vault: VaultSession
    let request: SecretImportRequest
    /// The message to show, or nil when canceled.
    let finish: (String?) -> Void

    @State private var chosen: Set<UUID>
    @State private var problem: String?

    init(vault: VaultSession, request: SecretImportRequest, finish: @escaping (String?) -> Void) {
        self.vault = vault
        self.request = request
        self.finish = finish
        // Both signals checked; one signal listed but left for the user to decide.
        _chosen = State(initialValue: Set(request.rows.filter { $0.likely && !$0.saved }.map(\.id)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("从「\(request.fileName)」导入").font(.panelHeader)
                Text("找到 \(request.rows.count) 个。名称和值都像密钥的已勾选；只有一项像的没有勾选，请确认后再导入。")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            Divider()
            List(request.rows) { row in
                Toggle(isOn: Binding(
                    get: { chosen.contains(row.id) },
                    set: { if $0 { chosen.insert(row.id) } else { chosen.remove(row.id) } }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(row.entry.name).font(.rowTitle)
                            if let provider = SecretProvider.find(row.entry.provider) {
                                Text(provider.name).font(.rowMeta).foregroundStyle(.secondary)
                            }
                            if row.saved {
                                Text("已保存").font(.rowMeta).foregroundStyle(.secondary)
                            } else if !row.likely {
                                Text("待确认").font(.rowMeta).foregroundStyle(Color.amberText)
                            }
                        }
                        Text("\(row.entry.masked)  ·  \(row.location)")
                            .font(.toolCode)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(row.saved)
            }
            Divider()
            HStack {
                if let problem { Text(problem).font(.caption).foregroundStyle(Color.bellRed) }
                Spacer()
                Button("取消", role: .cancel) { finish(nil) }.keyboardShortcut(.cancelAction)
                Button("导入 \(chosen.count) 个", action: importChosen)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty)
            }
            .padding(12)
        }
        .frame(width: 520, height: 480)
    }

    private func importChosen() {
        let entries = request.rows.filter { chosen.contains($0.id) }.map(\.entry)
        do {
            let result = try vault.add(entries)
            finish(result.skipped == 0 ? "已导入 \(result.added) 个" : "已导入 \(result.added) 个，跳过 \(result.skipped) 个（重复或不完整）")
        } catch {
            problem = error.localizedDescription
        }
    }
}

struct SecretArchivePasswordSheet: View {
    let vault: VaultSession
    let request: SecretArchiveRequest
    let finish: (SecretImportRequest?) -> Void

    @State private var password = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("打开加密备份").font(.panelHeader)
            Text("「\(request.fileName)」是加密的，请输入导出时设置的密码。").font(.rowDetail).foregroundStyle(.secondary)
            SecureField("密码", text: $password).onSubmit(open)
            if let problem { InlineError(problem) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { finish(nil) }.keyboardShortcut(.cancelAction)
                Button("打开", action: open).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    private func open() {
        do {
            let entries = try VaultArchive.open(request.data, password: password)
            finish(SecretImportRequest(fileName: request.fileName, archived: entries, vault: vault))
        } catch {
            problem = error.localizedDescription
        }
    }
}

// MARK: - Export

struct SecretExportSheet: View {
    enum Format: Hashable { case archive, dotenv }

    let vault: VaultSession
    let finish: (SecretExportFile?) -> Void

    @State private var chosen: Set<UUID>
    @State private var format = Format.archive
    @State private var password = ""
    @State private var confirmation = ""
    @State private var problem: String?
    @State private var status: String?

    init(vault: VaultSession, finish: @escaping (SecretExportFile?) -> Void) {
        self.vault = vault
        self.finish = finish
        _chosen = State(initialValue: Set(vault.entries.map(\.id)))
    }

    private var ready: Bool {
        !chosen.isEmpty && !vault.isAuthenticating
            && (format == .dotenv || (!password.isEmpty && password == confirmation))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    Picker("格式", selection: $format) {
                        Text("加密备份（.\(VaultArchive.fileExtension)）").tag(Format.archive)
                        Text("明文 .env").tag(Format.dotenv)
                    }
                    .pickerStyle(.radioGroup)
                    if format == .archive {
                        SecureField("导出密码", text: $password)
                        SecureField("再输一次", text: $confirmation)
                        if !confirmation.isEmpty && password != confirmation {
                            Text("两次输入的密码不一致").font(.caption).foregroundStyle(Color.bellRed)
                        }
                    } else {
                        Label("明文文件不受钥匙串保护，任何程序都能读取。只在需要时导出，用完删除。",
                              systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(Color.amberText)
                    }
                }
                Section("导出哪些（\(chosen.count)/\(vault.entries.count)）") {
                    ForEach(vault.entries) { entry in
                        Toggle(isOn: Binding(
                            get: { chosen.contains(entry.id) },
                            set: { if $0 { chosen.insert(entry.id) } else { chosen.remove(entry.id) } }
                        )) {
                            Text("\(entry.name)  ·  \(entry.envName)")
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let problem { Text(problem).font(.caption).foregroundStyle(Color.bellRed) }
                if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("取消", role: .cancel) { finish(nil) }.keyboardShortcut(.cancelAction)
                Button(vault.isAuthenticating ? "正在验证…" : "验证并导出…", action: export)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ready)
            }
            .padding(12)
        }
        .frame(width: 480, height: 520)
        .onChange(of: chosen) { _, _ in vault.touch() }
    }

    private func export() {
        problem = nil
        status = nil
        let ids = chosen
        Task {
            do {
                switch format {
                case .archive:
                    let data = try await vault.exportArchive(ids, password: password)
                    finish(SecretExportFile(name: "密钥备份.\(VaultArchive.fileExtension)", data: data, isPlainText: false))
                case .dotenv:
                    let text = try await vault.exportDotenv(ids)
                    finish(SecretExportFile(name: "keys.env", data: Data(text.utf8), isPlainText: true))
                }
            } catch AuthFailure.canceled {
                status = "已取消"
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
