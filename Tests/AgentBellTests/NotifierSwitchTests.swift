import BellCore
import Testing
@testable import AgentBell

@MainActor
struct NotifierSwitchTests {
    private func wants(_ work: BackgroundWork, _ kind: Notice.Kind, off: Set<String>) -> Bool {
        Notifier.wants(work, kind: kind) { !off.contains($0) }
    }

    @Test func everythingIsOnByDefault() {
        for work in BackgroundWork.allCases {
            for kind in [Notice.Kind.done, .failed, .message, .reminder, .lightReminder] {
                #expect(wants(work, kind, off: []))
            }
        }
    }

    @Test func backgroundWorkFollowsTheSessionSwitches() {
        let noDone: Set = [Notifier.Key.done]
        let noFailed: Set = [Notifier.Key.failed]
        for work in [BackgroundWork.review, .weekly, .task] {
            #expect(!wants(work, .done, off: noDone))
            #expect(wants(work, .failed, off: noDone))
            #expect(!wants(work, .failed, off: noFailed))
        }
        // A milestone is a task's reminder: its own switch, not these.
        #expect(wants(.task, .reminder, off: noDone.union(noFailed)))
    }

    @Test func reviewsAskedForAndColleaguesHaveTheirOwnSwitches() {
        #expect(!wants(.assigned, .message, off: [Notifier.Key.assigned]))
        #expect(wants(.incoming, .message, off: [Notifier.Key.assigned]))
        #expect(!wants(.incoming, .message, off: [Notifier.Key.peers]))
        #expect(wants(.assigned, .message, off: [Notifier.Key.peers]))
        // The user's own reminders and updates are not session news.
        let all: Set = [Notifier.Key.done, Notifier.Key.failed, Notifier.Key.assigned, Notifier.Key.peers]
        #expect(wants(.reminder, .reminder, off: all))
        #expect(wants(.update, .lightReminder, off: all))
    }
}
