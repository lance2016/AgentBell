import Foundation
import Observation

/// A tool page's 从文件导入…: Settings › 导入与导出 opens with the import pointed at the
/// page's scope and the file chooser already up, so the button does what it says.
@MainActor @Observable
final class TransferImportRequest {
    struct Pending: Equatable {
        /// The project the page shows, nil for 通用.
        let scope: String?
        let id = UUID()
    }

    static let shared = TransferImportRequest()

    private(set) var pending: Pending?

    func ask(scope: String?) {
        pending = Pending(scope: scope)
    }

    /// The request not yet acted on, once: a pane opened later never acts on it again.
    func take() -> Pending? {
        defer { pending = nil }
        return pending
    }
}
