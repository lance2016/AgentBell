import Foundation
import Network
import Testing
@testable import BellCore

struct PeerMessageTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func framesCarryTheirLength() throws {
        let body = Data("hello".utf8)
        let frame = try PeerFrame.encode(body)
        #expect(frame.count == PeerFrame.headerSize + body.count)
        #expect(PeerFrame.bodyLength(frame.prefix(PeerFrame.headerSize)) == body.count)
        #expect(frame.dropFirst(PeerFrame.headerSize) == body)
    }

    @Test func framesRefuseEmptyAndOversizedBodies() {
        #expect(throws: PeerError.tooLarge) { try PeerFrame.encode(Data()) }
        #expect(throws: PeerError.tooLarge) { try PeerFrame.encode(Data(count: PeerFrame.maxBody + 1)) }
        #expect(PeerFrame.bodyLength(Data([0, 0, 0, 0])) == nil)
        #expect(PeerFrame.bodyLength(Data([0xFF, 0xFF, 0xFF, 0xFF])) == nil)
        #expect(PeerFrame.bodyLength(Data([0, 1])) == nil)
    }

    @Test func messagesRoundTrip() throws {
        let message = PeerMessage(kind: .review, sender: "张三", repository: "robot-web", report: "## Review\n- x", sentAt: now)
        #expect(try PeerMessage.decode(message.encoded()) == message)
    }

    @Test func anotherProtocolVersionIsNamedAsSuch() throws {
        let message = PeerMessage(kind: .review, sender: "a", repository: nil, report: "r", sentAt: now)
        var object = try #require(JSONSerialization.jsonObject(with: message.encoded()) as? [String: Any])
        object["version"] = PeerMessage.protocolVersion + 1
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: PeerError.versionMismatch) { try PeerMessage.decode(data) }
    }

    @Test func malformedMessagesAreRefused() throws {
        #expect(throws: PeerError.invalid) { try PeerMessage.decode(Data("not json".utf8)) }
        let badID = PeerMessage(kind: .review, sender: "a", repository: nil, report: "r", id: "../../x", sentAt: now)
        #expect(throws: PeerError.invalid) { try PeerMessage.decode(badID.encoded()) }
        let noSender = PeerMessage(kind: .review, sender: "  ", repository: nil, report: "r", sentAt: now)
        #expect(throws: PeerError.invalid) { try PeerMessage.decode(noSender.encoded()) }
        let empty = PeerMessage(kind: .review, sender: "a", repository: nil, report: "\n", sentAt: now)
        #expect(throws: PeerError.invalid) { try PeerMessage.decode(empty.encoded()) }
    }

    @Test func aTestMessageReadsAsAReportOnABranchOfItsOwn() throws {
        let message = PeerMessage.test(sender: "张三", at: now)
        #expect(message.kind == .test)
        let header = try #require(ReviewHeader(message.report))
        #expect(header.sourceBranch == "test/agentbell-peer")
        #expect(message.report.contains("张三"))
        #expect(try PeerMessage.decode(message.encoded()) == message)
    }
}

struct ReviewInboxTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeInbox() -> ReviewInbox {
        ReviewInbox(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("inbox-\(UUID().uuidString)", isDirectory: true))
    }

    private func item(_ report: String, at offset: TimeInterval) -> InboxItem {
        InboxItem(message: PeerMessage(kind: .review, sender: "a", repository: "robot", report: report, sentAt: now),
                  receivedAt: now.addingTimeInterval(offset))
    }

    @Test func keepsItemsNewestFirstUntilDeleted() throws {
        let inbox = makeInbox()
        defer { try? FileManager.default.removeItem(at: inbox.root) }
        let older = item("older", at: 0)
        let newer = item("newer", at: 60)
        try inbox.save(older)
        try inbox.save(newer)
        try inbox.save(newer)
        #expect(inbox.load().map(\.id) == [newer.id, older.id])
        try inbox.delete(older.id)
        #expect(inbox.load().map(\.id) == [newer.id])
        try inbox.delete(older.id)
    }

    @Test func onlyUUIDsNameFiles() {
        let inbox = makeInbox()
        #expect(throws: PeerError.invalid) { try inbox.delete("../secrets") }
    }

    @Test func titlesComeFromTheHeader() {
        #expect(item("## Review\n- 审查范围 feat/a → main", at: 0).title == "评审 feat/a → main")
        #expect(item("# 一些意见\n正文", at: 0).title == "一些意见")
    }

    @Test func tasksMatchByRepositoryName() throws {
        let project = ProjectInfo(root: "/work/robot", branch: "feat/share")
        let task = DevTask(title: "照片分享", status: .inProgress, createdAt: now)
            .linking(TaskWorkspace(sessionID: "s", directory: "/work/robot", project: project, at: now))
        let header = try #require(ReviewHeader("## Review\n- 审查范围 feat/share → main"))
        #expect(header.matchingTasks([task], repositoryNamed: "robot").map(\.id) == [task.id])
        #expect(header.matchingTasks([task], repositoryNamed: nil).map(\.id) == [task.id])
        #expect(header.matchingTasks([task], repositoryNamed: "other").isEmpty)
    }
}

/// Real connections on this machine: no Bonjour, only the listener's port.
struct PeerTransportTests {
    private final class Received: @unchecked Sendable {
        private let lock = NSLock()
        private var messages: [PeerMessage] = []
        var all: [PeerMessage] { lock.withLock { messages } }
        func add(_ message: PeerMessage) { lock.withLock { messages.append(message) } }
    }

    private func local(_ port: UInt16) -> NWEndpoint {
        .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
    }

    @Test func aSentMessageIsHandedOverAndAcknowledged() async throws {
        let received = Received()
        let listener = try PeerListener(service: nil) { received.add($0) }
        defer { listener.stop() }
        let port = try await listener.start()
        let message = PeerMessage(kind: .review, sender: "a", repository: "robot", report: "## Review")
        try await PeerClient.send(message, to: local(port))
        // The wire keeps whole seconds of `sentAt`.
        #expect(received.all.map(\.id) == [message.id])
        #expect(received.all.first?.report == message.report)
    }

    @Test func theReceiversRefusalComesBack() async throws {
        let listener = try PeerListener(service: nil) { _ in throw PeerError.refused("磁盘满了") }
        defer { listener.stop() }
        let port = try await listener.start()
        await #expect(throws: PeerError.refused(PeerError.refused("磁盘满了").localizedDescription)) {
            try await PeerClient.send(PeerMessage.test(sender: "a"), to: local(port))
        }
    }

    @Test func nobodyListeningIsUnreachable() async throws {
        // Take a free port, then close it.
        let listener = try PeerListener(service: nil) { _ in }
        let port = try await listener.start()
        listener.stop()
        try await Task.sleep(for: .milliseconds(100))
        do {
            try await PeerClient.send(PeerMessage.test(sender: "a"), to: local(port), timeout: 3)
            Issue.record("sending to a closed port succeeded")
        } catch let error as PeerError {
            switch error {
            case .unreachable, .connection, .timeout: break
            default: Issue.record("unexpected \(error)")
            }
        }
    }
}

struct PeerFollowUpTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func handledItemsKeepTheirStateAndStopCounting() throws {
        let inbox = ReviewInbox(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("inbox-\(UUID().uuidString)", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: inbox.root) }
        let item = InboxItem(message: PeerMessage(kind: .review, sender: "a", repository: nil, report: "r", sentAt: now),
                             receivedAt: now)
        #expect(item.counts)
        let handled = item.handled(true, at: now)
        try inbox.save(handled)
        let loaded = try #require(inbox.load().first)
        #expect(loaded.isHandled && !loaded.counts)
        #expect(!loaded.handled(false).isHandled)
        let test = InboxItem(message: .test(sender: "a", at: now), receivedAt: now)
        #expect(!test.counts)
    }

    @Test func itemsSavedBeforeTheHandledStateStillRead() throws {
        let message = PeerMessage(kind: .review, sender: "a", repository: nil, report: "r", sentAt: now)
        var object = try #require(JSONSerialization.jsonObject(
            with: PeerCoding.encoder.encode(InboxItem(message: message, receivedAt: now))) as? [String: Any])
        object["handledAt"] = nil
        let item = try PeerCoding.decoder.decode(InboxItem.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(!item.isHandled)
    }

    @Test func theSentLogKeepsEachReviewsRecipientsInOrder() throws {
        let log = SentLog(file: FileManager.default.temporaryDirectory.appendingPathComponent("sent-\(UUID().uuidString).json"))
        defer { try? FileManager.default.removeItem(at: log.file) }
        #expect(log.load().isEmpty)
        try log.add(SentNote(name: "张三", at: now), for: "r1")
        try log.add(SentNote(name: "李四", at: now.addingTimeInterval(60)), for: "r1")
        try log.add(SentNote(name: "王五", at: now), for: "r2")
        let notes = log.load()
        #expect(notes["r1"]?.map(\.name) == ["张三", "李四"])
        #expect(notes["r2"]?.map(\.name) == ["王五"])
    }

    @Test func networkFailuresAreExplainedInPlainWords() {
        #expect(PeerError.reason(.posix(.ECONNREFUSED)).contains("没有开启接收"))
        #expect(PeerError.reason(.posix(.EHOSTUNREACH)).contains("合上了电脑"))
        #expect(PeerError.reason(.dns(PeerError.policyDenied)).contains("本地网络"))
        #expect(PeerError.reason(.dns(PeerError.noSuchRecord)).contains("离线"))
    }

    @Test func colleaguesOfTheSameNameAreToldApartByTheirMac() {
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 1)
        let a = PeerEndpoint(name: "张三", deviceID: "a", host: "张三的 MacBook", endpoint: endpoint)
        let b = PeerEndpoint(name: "张三", deviceID: "b", host: "张三的 iMac", endpoint: endpoint)
        let c = PeerEndpoint(name: "李四", deviceID: "c", host: "李四的 Mac", endpoint: endpoint)
        #expect(a.title(among: [a, b, c]) == "张三（张三的 MacBook）")
        #expect(c.title(among: [a, b, c]) == "李四")
    }
}

struct PeerSendingTests {
    private let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 1)

    @Test func theMRAuthorIsKnownByNameOrUsername() {
        let byName = PeerEndpoint(name: "张三", deviceID: "a", endpoint: endpoint)
        let byUsername = PeerEndpoint(name: "ZhangSan ", deviceID: "b", endpoint: endpoint)
        let other = PeerEndpoint(name: "陈", deviceID: "c", endpoint: endpoint)
        #expect(byName.isAuthor("张三（zhangsan）"))
        #expect(byUsername.isAuthor("张三（zhangsan）"))
        #expect(byUsername.isAuthor("zhangsan"))
        #expect(!other.isAuthor("张三（zhangsan）"))
        #expect(!byName.isAuthor(nil))
    }

    @Test func copiesCarryTheUsersOwnWordsOnlyWhenSet() {
        #expect(ReportCopy.text("## Review", prefix: "") == "## Review")
        #expect(ReportCopy.text("## Review", prefix: " \n") == "## Review")
        #expect(ReportCopy.text("## Review", prefix: "先分析每条意见\n") == "先分析每条意见\n\n## Review")
    }
}
