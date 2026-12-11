import Testing
@testable import BellCore

struct BranchCheckoutTests {
    private let checkouts = [
        ProjectCheckout(path: "/work/robot", branch: "main"),
        ProjectCheckout(path: "/work/robot-voice", branch: "feat/voice"),
        ProjectCheckout(path: "/reviews/robot", branch: "6f010a4", isDetached: true),
    ]

    @Test func goesToTheCheckoutAlreadyOnTheBranch() {
        #expect(BranchCheckout.place(branch: "feat/voice", checkouts: checkouts, isProtected: false, exists: true)
            == .existing("/work/robot-voice"))
    }

    @Test func aBranchCheckedOutNowhereGetsAWorktree() {
        #expect(BranchCheckout.place(branch: "fix/ask", checkouts: checkouts, isProtected: false, exists: true)
            == .newWorktree("fix/ask"))
        // A detached review checkout at that commit is not the branch.
        #expect(BranchCheckout.place(branch: "6f010a4", checkouts: checkouts, isProtected: false, exists: true)
            == .newWorktree("6f010a4"))
    }

    @Test func noBranchALongLivedOneOrOneGoneStartsNewWork() {
        #expect(BranchCheckout.place(branch: nil, checkouts: checkouts, isProtected: true, exists: false) == .newBranch)
        #expect(BranchCheckout.place(branch: "main", checkouts: checkouts, isProtected: true, exists: true) == .newBranch)
        // Merged and deleted since.
        #expect(BranchCheckout.place(branch: "fix/merged", checkouts: checkouts, isProtected: false, exists: false)
            == .newBranch)
    }

    @Test func aDetachedCommitStaysWhereItIs() {
        #expect(BranchCheckout.place(branch: "8cd28b3", checkouts: checkouts, isProtected: false,
                                     exists: false, isCommit: true) == .stay)
    }

    @Test func notesSayHowTheBranchStands() {
        #expect(BranchCheckout.notes("fix/a", .init(local: true, remote: true)).isEmpty)
        #expect(BranchCheckout.notes("fix/a", .init(local: true, remote: false)).isEmpty)
        #expect(BranchCheckout.notes("fix/a", .init(local: true, remote: true, ahead: 2)).isEmpty)
        #expect(BranchCheckout.notes("fix/a", .init(local: false, remote: true)).first?.contains("origin/fix/a") == true)
        #expect(BranchCheckout.notes("fix/a", .init(local: true, remote: true, ahead: 15, behind: 16)).first?
            .contains("本地多 15 个提交，origin 多 16 个") == true)
        #expect(BranchCheckout.notes("fix/a", .init(local: true, remote: true, behind: 3)).first?.contains("落后 3 个") == true)
    }

}
