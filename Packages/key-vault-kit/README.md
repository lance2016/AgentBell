# key-vault-kit

给 macOS 小工具用的个人 API key 库底层：模型、识别、导入解析、加密导出，以及钥匙串存储和触控 ID 门禁。界面由使用它的 App 自己写。

- `KeyVaultCore`：`SecretEntry`、`SecretVault`、提供方识别、`.env`／JSON／TOML／YAML 导入解析、加密导出（PBKDF2 + AES-GCM）和 `.env` 导出。
- `KeyVaultStore`：`VaultSession`，把上锁规则收在一处：解锁前不读钥匙串，离开、空闲、锁屏时上锁，每次导出都重新验证，同一时间只有一个验证弹窗。

放在 AgentBell 仓库的 `Packages/key-vault-kit`，不单独发布。AgentBell 用 `.package(path: "Packages/key-vault-kit")` 引用；本机的其他 App 用指向这个目录的路径引用。改这里的代码要同时照顾两边，改完先跑本包的测试：

```sh
swift test --package-path Packages/key-vault-kit
```

```swift
let vault = VaultSession(service: "\(Bundle.main.bundleIdentifier!).key-vault", label: "我的 App · 密钥库")
try await vault.unlock()
```

要求 macOS 14、Swift 6。包里没有资源文件，手动拼 `.app` 的打包脚本也能直接用。设计和验证记录见 [docs/design.md](docs/design.md)。
