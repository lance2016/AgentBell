# key-vault-kit 设计

给 macOS 小工具用的个人 API key 库：创建、从配置文件批量导入并识别、查看（Touch ID）、导出。
这个包只提供底层逻辑和安全规则，每个 App 自己写界面。

## 分层

| 模块 | 内容 | 依赖 |
|---|---|---|
| `KeyVaultCore` | `SecretEntry`、`SecretVault`、提供方识别、导入解析、加密导出、`.env` 导出 | Foundation、CryptoKit、CommonCrypto |
| `KeyVaultStore` | `VaultSession`（锁定规则）、`KeychainBackend`、`LocalAuthenticator`、`SecretClipboard` | AppKit、Security、LocalAuthentication |

App 只和 `VaultSession` 打交道，没有绕过它直接读 Keychain 的接口。
包里不放资源文件：使用方的打包脚本不会拷贝 SPM 资源包，用了 `Bundle.module` 会在运行时崩溃。

## 存储

- 整个密钥库是登录钥匙串里的**一条** generic password 记录，值是 `SecretVault` 的 JSON。
  service 由 App 传入，约定为 `<bundleID>.key-vault`，account 固定为 `vault`。
- 不用 data protection keychain：它需要 `keychain-access-groups` 权限和描述文件，免费开发者账号做不到。
- 每个 App 各存各的。要在 App 之间或电脑之间搬，用加密导出（`.keyvault`）。

## 安全规则（都在 `VaultSession` 里）

1. 解锁之前不读 Keychain。
2. 上锁时清空内存里的密钥库。
3. 空闲 `idleTimeout`（默认 5 分钟）、屏幕休眠、锁屏、系统休眠、切换用户时自动上锁。
4. 每次导出都重新验证身份，不吃解锁的宽限期。
5. 同一时间只允许一个验证弹窗；第二个请求返回 `busy`。
6. 解锁弹窗还开着时如果上了锁（比如离开了页面），验证通过也不会打开密钥库，按「已取消」处理。
7. 先写 Keychain，成功后才更新内存。
8. 复制到剪贴板时带 `org.nspasteboard.ConcealedType`，60 秒后如果剪贴板没被别人改过就清空。

指纹是 App 层面的门禁（`LAContext`，`.deviceOwnerAuthentication`，没有 Touch ID 时退回 Mac 的登录密码。弹窗的原因和按钮文字都写明「登录密码」，避免和 Apple 账户密码混淆），
不是 Keychain 层面的强制绑定，原因同上。

## 导入识别

- 支持 `.env`、shell 配置、JSON（递归）、TOML 和简单 YAML 的 `key = value` / `key: value`。
- 两个信号：变量名像密钥（含 KEY、TOKEN、SECRET、PASSWORD 等词）；值符合已知提供方格式。
  两个都命中是高可信，默认勾选；只命中一个是低可信，列出但不勾。
- 过滤占位符（`your-…`、`${VAR}`、`<…>`、`xxxx` 等）、URL、路径、布尔值和数字。
- 同一文件里重复的值只列一次；已经保存过的值由 App 用 `isSaved(fingerprint:)` 标出来。

## 加密导出格式

JSON 信封：`kind`、`version`、`iterations`、`salt`、`sealed`。
密码经 PBKDF2-SHA256（默认 600,000 次）派生 256 位密钥，用 AES-GCM 加密整个 `SecretVault`。

## 验证记录（2026-12-08）

用开发证书签名的测试程序验证过：

- 一条记录存 100KB 和 1MB 都正常，读写不超过 72ms。
- 同一证书重新打包后能静默读取；钥匙串认的是 bundle ID 加证书名称，证书续签后名称不变就不受影响。
- ad-hoc 签名冒充同一 bundle ID、或者同一证书的另一个 bundle ID，读取都被拒（`-25293`）。
- data protection keychain 返回 `-34018`（缺少权限）。
- 不抢焦点的悬浮面板、App 不在前台时，Touch ID 弹窗能正常出现。
- 第二个验证开始会让第一个返回 `-4`（systemCancel），所以要串行。

## 使用方式

这个包放在 AgentBell 仓库的 `Packages/key-vault-kit`，不单独发布，也没有单独的版本号。

- AgentBell：`.package(path: "Packages/key-vault-kit")`。CI 会单独跑本包的测试。
- 本机的其他 App（例如 robot-api-console）：用路径引用这个目录。它们只在本机打包，所以路径依赖没有问题。

改动要同时照顾所有使用方，接口有变化时一起改。
