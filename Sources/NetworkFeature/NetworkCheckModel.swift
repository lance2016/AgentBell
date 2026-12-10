import BellCore
import Observation
import SwiftUI

/// The connectivity check in progress or last finished. Shared, so leaving the network
/// page and coming back keeps the result, and a running check keeps going.
@MainActor @Observable
final class NetworkCheckModel {
    static let shared = NetworkCheckModel()

    private(set) var steps = NetworkCheckModel.blankSteps
    private(set) var conclusion: NetworkDiagnosis.Conclusion?
    /// The target the steps are about, as checked.
    private(set) var checked: NetworkTarget?
    private(set) var isRunning = false
    /// The last run was stopped before it finished.
    private(set) var wasStopped = false
    private var task: Task<Void, Never>?
    /// Reports from a stopped run are dropped: each run has its own number.
    private var run = 0

    private static var blankSteps: [NetworkDiagnosis.Step] {
        NetworkDiagnosis.Layer.allCases.map { NetworkDiagnosis.Step(layer: $0) }
    }

    func start(_ target: NetworkTarget) {
        task?.cancel()
        run += 1
        let current = run
        steps = Self.blankSteps
        conclusion = nil
        checked = target
        isRunning = true
        wasStopped = false
        task = Task {
            let findings = await NetworkCheck.run(target) { [weak self] step in
                guard let self, self.run == current else { return }
                self.apply(step)
            }
            guard run == current else { return }
            let found = NetworkDiagnosis.conclusion(findings)
            conclusion = found
            isRunning = false
            AccessibilityNotification.Announcement(found.text).post()
        }
    }

    func stop() {
        guard isRunning else { return }
        task?.cancel()
        run += 1
        isRunning = false
        wasStopped = true
        steps = steps.map { step in
            guard step.status == .running || step.status == .pending else { return step }
            var stopped = step
            stopped.status = .skipped
            stopped.summary = "已停止"
            return stopped
        }
        conclusion = NetworkDiagnosis.Conclusion(headline: "检查已停止")
    }

    private func apply(_ step: NetworkDiagnosis.Step) {
        steps = steps.map { $0.layer == step.layer ? step : $0 }
    }
}
