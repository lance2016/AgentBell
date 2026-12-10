import BellCore
import Observation

/// The toolbox settings in use: read once at launch, replaced by an import.
@MainActor @Observable
public final class ToolboxConfigStore {
    public static let shared = ToolboxConfigStore()

    public private(set) var config = ToolboxConfig.load()

    var environments: [WorkerLogPath.Environment] { config?.workerLogs?.environments ?? [] }

    /// Replaces the settings with the file's; the message says what changed.
    public func importConfig(_ imported: ToolboxConfig) throws -> String {
        try imported.save()
        let replaced = config != nil
        config = imported
        let names = imported.workerLogs?.environments.map(\.name).joined(separator: "、") ?? ""
        return (replaced ? "已替换原来的配置" : "已导入配置") + "，环境：\(names)"
    }
}
