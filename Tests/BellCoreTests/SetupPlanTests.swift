import Foundation
import Testing
@testable import BellCore

struct SetupPlanTests {
    private let all = Set(SetupStep.allCases)

    // MARK: - Which launch

    @Test func aMacThatNeverRanLUMOIsAFirstInstall() {
        let record = SetupRecord(lastVersion: nil, finished: false, done: nil)
        #expect(SetupPlan.launch(record, version: "2.55.0", ranBefore: false) == .firstInstall)
    }

    @Test func aCopyFromBeforeTheSetupWindowIsAnUpdateWithNoRecord() {
        let record = SetupRecord(lastVersion: nil, finished: false, done: nil)
        #expect(SetupPlan.launch(record, version: "2.55.0", ranBefore: true) == .update(knowsBefore: false))
    }

    @Test func anUnfinishedFirstSetupComesBackAsAFirstInstall() {
        let record = SetupRecord(lastVersion: "2.55.0", finished: false, done: [.claude])
        #expect(SetupPlan.launch(record, version: "2.55.0", ranBefore: true) == .firstInstall)
        // Even across an update: the welcome was never finished.
        #expect(SetupPlan.launch(record, version: "2.56.0", ranBefore: true) == .firstInstall)
    }

    @Test func aNewVersionAfterAFinishedSetupIsAnUpdate() {
        let record = SetupRecord(lastVersion: "2.55.0", finished: true, done: [.claude, .hooks])
        #expect(SetupPlan.launch(record, version: "2.56.0", ranBefore: true) == .update(knowsBefore: true))
    }

    @Test func theSameVersionAgainIsAnOrdinaryLaunch() {
        let record = SetupRecord(lastVersion: "2.55.0", finished: true, done: [])
        #expect(SetupPlan.launch(record, version: "2.55.0", ranBefore: true) == .same)
    }

    // MARK: - Which steps

    @Test func aFirstInstallListsEveryStepThatApplies() {
        let steps = SetupPlan.steps(for: .firstInstall, available: all.subtracting([.terminalControl]),
                                    known: all, done: [.claude], before: nil)
        #expect(steps == [.claude, .hooks, .notifications, .accessibility])
    }

    @Test func anOrdinaryLaunchNeverOpensTheWindow() {
        #expect(SetupPlan.steps(for: .same, available: all, known: all, done: [], before: all) == nil)
    }

    @Test func anUpdateListsOnlyWhatItBroke() {
        // Accessibility was on and is off now; notifications were never on.
        let steps = SetupPlan.steps(for: .update(knowsBefore: true), available: all, known: all,
                                    done: [.claude, .hooks, .terminalControl],
                                    before: [.claude, .hooks, .terminalControl, .accessibility])
        #expect(steps == [.accessibility])
    }

    @Test func anUpdateAlsoListsARequiredStepThatIsOff() {
        let steps = SetupPlan.steps(for: .update(knowsBefore: true), available: all, known: all,
                                    done: [.claude], before: [.claude])
        #expect(steps == [.hooks])
    }

    @Test func anUpdateWithEverythingStillOnStaysShut() {
        let steps = SetupPlan.steps(for: .update(knowsBefore: true), available: all, known: all,
                                    done: [.claude, .hooks], before: [.claude, .hooks])
        #expect(steps == nil)
    }

    @Test func anUpdateWithNoRecordListsEverythingOffOnce() {
        let steps = SetupPlan.steps(for: .update(knowsBefore: false), available: all, known: all,
                                    done: [.claude, .hooks, .notifications], before: nil)
        #expect(steps == [.terminalControl, .accessibility])
    }

    @Test func anUpdateLeavesOutWhatCannotBeReadYet() {
        // The terminal is not running, so its permission is unknown: not called broken.
        let steps = SetupPlan.steps(for: .update(knowsBefore: true), available: all,
                                    known: all.subtracting([.terminalControl]),
                                    done: [.claude, .hooks], before: [.claude, .hooks, .terminalControl])
        #expect(steps == nil)
    }

    // MARK: - Record and finish

    @Test func theRecordKeepsWhatCouldNotBeRead() {
        let record = SetupPlan.record(done: [.claude, .hooks], known: all.subtracting([.terminalControl]),
                                      before: [.terminalControl, .accessibility])
        // Accessibility was read as off now; terminal control keeps its old value.
        #expect(record == [.claude, .hooks, .terminalControl])
    }

    @Test func finishingWaitsOnlyForRequiredSteps() {
        let steps: [SetupStep] = [.claude, .hooks, .notifications, .accessibility]
        #expect(!SetupPlan.canFinish(steps, done: [.claude, .notifications, .accessibility]))
        #expect(SetupPlan.canFinish(steps, done: [.claude, .hooks]))
        // An update listing only recommended steps can always be closed.
        #expect(SetupPlan.canFinish([.accessibility], done: []))
    }
}
