import Foundation

/// One repository's delivery in a task: what a summary being written or an MR form being
/// filled in is for.
struct DeliveryKey: Hashable, Sendable {
    let task: UUID
    /// The repository's name, as `TaskWorkspace.projectName` gives it.
    let repository: String
}
