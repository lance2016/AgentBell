import BellCore
import Foundation
import Observation

/// What was typed into the toolbox's cards. Shared, so leaving the page and coming back
/// keeps it, as on 网络; in memory only. The JWT card keeps its token to itself on purpose.
@MainActor @Observable
final class ToolboxInputs {
    static let shared = ToolboxInputs()

    var room = ""
    /// The log day as the picker shows it; robot's folders are in China time.
    var logDate = WorkerLogPath.todayInChina()
    var id = ""
    var timestamp = ""
}
