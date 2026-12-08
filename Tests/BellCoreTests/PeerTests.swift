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

    @Test func plainMessagesCarryTextAndNoReport() throws {
        let message = PeerMessage.message(sender: "张三", avatar: "🦊", text: "下午三点对一下接口？", at: now)
        #expect(message.kind == .message && message.report.isEmpty)
        #expect(try PeerMessage.decode(message.encoded()) == message)
        let item = InboxItem(message: message, receivedAt: now)
        #expect(item.title == "下午三点对一下接口？" && item.header == nil && item.counts)

        let blank = PeerMessage.message(sender: "张三", text: " \n ", at: now)
        #expect(throws: PeerError.invalid) { try PeerMessage.decode(blank.encoded()) }
        let long = PeerMessage.message(sender: "张三", text: String(repeating: "长", count: PeerMessage.maxText + 1), at: now)
        #expect(throws: PeerError.invalid) { try PeerMessage.decode(long.encoded()) }
    }

    @Test func aKindFromANewerCopyIsNamedAsSuch() throws {
        let message = PeerMessage.message(sender: "a", text: "hi", at: now)
        var object = try #require(JSONSerialization.jsonObject(with: message.encoded()) as? [String: Any])
        object["kind"] = "sticker"
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: PeerError.unsupportedKind) { try PeerMessage.decode(data) }
    }

    @Test func repliesCarryAStableCodeBesideTheirReason() throws {
        let refused = PeerReply(PeerError.refused("对方关闭了戳一戳", code: .nudgesOff))
        #expect(refused.error == "对方关闭了戳一戳" && refused.refusal == .nudgesOff)
        let decoded = try PeerReply.decode(refused.encoded())
        #expect(decoded == refused)
        #expect(PeerReply(PeerError.unsupportedKind).refusal == .unsupportedKind)
        #expect(PeerReply(PeerError.invalid).error == PeerError.invalid.localizedDescription)
        // An older copy sends the reason alone; a newer one may send a code this one does not know.
        #expect(try PeerReply.decode(Data(#"{"error":"消息格式不对"}"#.utf8)).refusal == nil)
        #expect(try PeerReply.decode(Data(#"{"error":"x","code":"future_code"}"#.utf8)).refusal == nil)
        #expect(try PeerReply.decode(PeerReply.ok.encoded()).error == nil)
    }

    @Test func anOlderReceiverIsToldApartFromARefusal() {
        #expect(PeerError.refused(PeerError.invalid.localizedDescription).isFromOlderReceiver)
        #expect(PeerError.refused("x", code: .unsupportedKind).isFromOlderReceiver)
        #expect(!PeerError.refused(PeerError.invalid.localizedDescription, code: .invalid).isFromOlderReceiver)
        #expect(!PeerError.refused("对方关闭了戳一戳", code: .nudgesOff).isFromOlderReceiver)
        #expect(!PeerError.timeout.isFromOlderReceiver)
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
        #expect(item("## Review\n- 审查范围 feat/a → main", at: 0).title == "审查 feat/a → main")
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
        let listener = try PeerListener(service: nil) { _ in throw PeerError.refused("磁盘满了", code: .notSaved) }
        defer { listener.stop() }
        let port = try await listener.start()
        await #expect(throws: PeerError.refused("磁盘满了", code: .notSaved)) {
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

    @Test func openingAMessageHandlesItButAReportWaits() {
        let message = InboxItem(message: .message(sender: "a", text: "晚上聚餐", at: now), receivedAt: now)
        #expect(message.counts)
        let read = message.opened(at: now)
        #expect(read.isHandled && !read.counts)
        #expect(read.opened(at: now.addingTimeInterval(60)) == read)
        let report = InboxItem(message: PeerMessage(kind: .review, sender: "a", repository: nil, report: "r", sentAt: now),
                               receivedAt: now)
        #expect(report.opened(at: now) == report)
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

    @Test func colleaguesOfTheSameNameAreToldApartByTheirDevice() {
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 1)
        let a = PeerEndpoint(name: "认真的水獭", deviceID: "3F7A-1", avatar: "🦦", endpoint: endpoint)
        let b = PeerEndpoint(name: "认真的水獭", deviceID: "9C2B-2", endpoint: endpoint)
        let c = PeerEndpoint(name: "李四", deviceID: "c", endpoint: endpoint)
        #expect(a.title(among: [a, b, c]) == "认真的水獭（#3F7A）")
        #expect(a.label(among: [a, b, c]) == "🦦 认真的水獭（#3F7A）")
        #expect(c.label(among: [a, b, c]) == "李四")
    }

    /// Replying goes to the device that sent it, even when two colleagues share a name or
    /// the sender has renamed; a copy before 2.28.0 is still matched by name and avatar.
    @Test func aMessageFindsItsSenderByDeviceElseByName() {
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 1)
        let a = PeerEndpoint(name: "认真的水獭", deviceID: UUID().uuidString, avatar: "🦦", endpoint: endpoint)
        let b = PeerEndpoint(name: "认真的水獭", deviceID: UUID().uuidString, avatar: "🦦", endpoint: endpoint)
        let peers = [a, b]
        #expect(PeerMessage.message(sender: "认真的水獭", avatar: "🦦", senderID: b.deviceID, text: "hi")
            .sender(among: peers) == b)
        #expect(PeerMessage.message(sender: "改了名", senderID: a.deviceID, text: "hi").sender(among: peers) == a)
        #expect(PeerMessage.message(sender: "认真的水獭", senderID: UUID().uuidString, text: "hi")
            .sender(among: peers) == nil)
        #expect(PeerMessage.message(sender: "认真的水獭", avatar: "🦦", text: "hi").sender(among: peers) == a)
    }
}

struct PeerSendingTests {
    private let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 1)

    @Test func theMRAuthorIsKnownByNameOrUsername() {
        let byName = PeerEndpoint(name: "张三", deviceID: "a", endpoint: endpoint)
        let byUsername = PeerEndpoint(name: "ZhangSan ", deviceID: "b", endpoint: endpoint)
        let other = PeerEndpoint(name: "陈", deviceID: "c", endpoint: endpoint)
        #expect(byName.isPerson("张三（zhangsan）"))
        #expect(byUsername.isPerson("张三（zhangsan）"))
        #expect(byUsername.isPerson("zhangsan"))
        #expect(!other.isPerson("张三（zhangsan）"))
        #expect(!byName.isPerson(nil))
    }

    @Test func copiesCarryTheUsersOwnWordsOnlyWhenSet() {
        #expect(ReportCopy.text("## Review", prefix: "") == "## Review")
        #expect(ReportCopy.text("## Review", prefix: " \n") == "## Review")
        #expect(ReportCopy.text("## Review", prefix: "先分析每条意见\n") == "先分析每条意见\n\n## Review")
    }
}

struct NudgeTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let url = "https://gitlab.example.com/group/demo/-/merge_requests/42"

    private func note(_ person: String, minutesAgo: Double, url: String? = nil, rang: Bool = true) -> NudgeNote {
        NudgeNote(mergeRequest: url ?? self.url, person: person, at: now.addingTimeInterval(-minutesAgo * 60), rang: rang)
    }

    @Test func nudgesCarryAnMRLinkAndNoReport() throws {
        let nudge = PeerMessage.nudge(sender: "张三", mergeRequest: url, title: "fix", head: "d588", at: now)
        let decoded = try PeerMessage.decode(nudge.encoded())
        #expect(decoded.kind == .nudge && decoded.mergeRequest == url && decoded.head == "d588")
        let noLink = PeerMessage.nudge(sender: "a", mergeRequest: "!42", title: "fix", head: "d588", at: now)
        #expect(throws: PeerError.invalid) { try PeerMessage.decode(noLink.encoded()) }
    }

    @Test func aSenderWaitsBetweenNudgesAndStopsForTheDay() {
        #expect(NudgePolicy.nextAllowed([], mergeRequest: url, to: "d", now: now) == nil)
        let recent = [note("d", minutesAgo: 10)]
        #expect(NudgePolicy.nextAllowed(recent, mergeRequest: url + "/diffs", to: "d", now: now)
            == now.addingTimeInterval(20 * 60))
        #expect(NudgePolicy.nextAllowed(recent, mergeRequest: url, to: "other", now: now) == nil)
        let three = [note("d", minutesAgo: 600), note("d", minutesAgo: 300), note("d", minutesAgo: 60)]
        #expect(NudgePolicy.nextAllowed(three, mergeRequest: url, to: "d", now: now)
            == now.addingTimeInterval(-600 * 60 + NudgePolicy.day))
        let yesterday = [note("d", minutesAgo: 25 * 60), note("d", minutesAgo: 24 * 60 + 1), note("d", minutesAgo: 60)]
        #expect(NudgePolicy.nextAllowed(yesterday, mergeRequest: url, to: "d", now: now) == nil)
    }

    @Test func theNextNudgeSaysTomorrowWhenItIsNotToday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let afternoon = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 15)))
        let later = afternoon.addingTimeInterval(30 * 60)
        #expect(NudgePolicy.waitText(until: later, now: afternoon, calendar: calendar) == "15:30")
        // Three nudges since 10:00 today: the next is tomorrow at 10:00, not a time already past.
        let tomorrow = afternoon.addingTimeInterval(19 * 3600)
        #expect(NudgePolicy.waitText(until: tomorrow, now: afternoon, calendar: calendar) == "明天 10:00")
    }

    @Test func aReceiverRingsOncePerMRAWhileAndCapsEachSender() {
        #expect(NudgePolicy.rings([], mergeRequest: url, from: "张三", now: now))
        #expect(!NudgePolicy.rings([note("李四", minutesAgo: 5)], mergeRequest: url, from: "张三", now: now))
        #expect(NudgePolicy.rings([note("李四", minutesAgo: 5, rang: false)], mergeRequest: url, from: "张三", now: now))
        #expect(NudgePolicy.rings([note("李四", minutesAgo: 40)], mergeRequest: url, from: "张三", now: now))
        let five = (1...5).map { note("张三", minutesAgo: Double($0 * 60), url: url.replacingOccurrences(of: "42", with: "\($0)")) }
        #expect(!NudgePolicy.rings(five, mergeRequest: url, from: "张三", now: now))
        #expect(NudgePolicy.rings(five, mergeRequest: url, from: "李四", now: now))
    }

    @Test func theLogKeepsOnlyTheLastDay() throws {
        let log = NudgeLog(file: FileManager.default.temporaryDirectory.appendingPathComponent("nudges-\(UUID().uuidString).json"))
        defer { try? FileManager.default.removeItem(at: log.file) }
        try log.add(sent: note("d", minutesAgo: 25 * 60), now: now)
        let record = try log.add(received: note("张三", minutesAgo: 1), now: now)
        #expect(record.sent.isEmpty && record.received.count == 1)
        #expect(log.load() == record)
        #expect(record.received(for: url + "/diffs", now: now).map(\.person) == ["张三"])
    }

    @Test func targetsListTheMRsReviewers() throws {
        let json = """
        {"web_url":"\(url)","title":"fix","sha":"d588","reviewers":[{"username":"zhangsan","name":"张三"},{"username":"x"}]}
        """
        let target = try #require(NudgeTarget.decode(Data(json.utf8)))
        #expect(target.reviewers.map(\.text) == ["张三（zhangsan）", "x"])
        #expect(target.reviewers.map(\.displayName) == ["张三", "x"])
        #expect(target.head == "d588")
    }
}

struct PeerGitLabNameTests {
    @Test func colleaguesAreFoundByTheirGitLabUsernameWhateverTheirDisplayName() {
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 1)
        let colleague = PeerEndpoint(name: "认真的水獭", deviceID: "a",
                                     gitlabDigests: [PeerProfile.digest(gitLabUsername: "zhangsan")], endpoint: endpoint)
        #expect(colleague.isPerson("张三（zhangsan）"))
        #expect(colleague.isPerson("ZhangSan"))
        #expect(!colleague.isPerson("李四（lisi）"))
        #expect(!PeerEndpoint(name: "", deviceID: "b", endpoint: endpoint).isPerson("（）"))
    }
}

struct PeerProfileTests {
    @Test func randomIdentitiesPairANameWithItsAnimal() {
        for _ in 0..<20 {
            let identity = PeerProfile.randomIdentity()
            let animal = PeerProfile.animals.first { identity.name.hasSuffix($0.0) }
            #expect(animal?.1 == identity.avatar)
            #expect(PeerProfile.adjectives.contains { identity.name.hasPrefix($0) })
        }
    }

    @Test func aChosenNameOrAvatarCountsAsTheUsersOwn() {
        #expect(!PeerProfile.isCustomized(name: "", randomName: "认真的水獭", avatar: "🦦"))
        #expect(!PeerProfile.isCustomized(name: "认真的水獭", randomName: "认真的水獭", avatar: "🦦"))
        #expect(PeerProfile.isCustomized(name: "张三", randomName: "认真的水獭", avatar: "🦦"))
        #expect(PeerProfile.isCustomized(name: "", randomName: "认真的水獭", avatar: "🐙"))
        #expect(!PeerProfile.isCustomized(name: "", randomName: "好奇的猫头鹰", avatar: "🦉"))
    }

    @Test func avatarsAreOneEmoji() {
        #expect(PeerProfile.avatar(" 🦦 ") == "🦦")
        #expect(PeerProfile.avatar("👩‍💻") == "👩‍💻")
        #expect(PeerProfile.avatar("🐿️") == "🐿️")
        #expect(PeerProfile.avatar("a") == nil)
        #expect(PeerProfile.avatar("1") == nil)
        #expect(PeerProfile.avatar("🦦🦦") == nil)
        #expect(PeerProfile.avatar("") == nil)
        #expect(PeerProfile.presetAvatars.allSatisfy { PeerProfile.avatar($0) == $0 })
    }

    @Test func gitLabUsernamesGoOutOnlyAsDigests() {
        let digest = PeerProfile.digest(gitLabUsername: "zhangsan")
        #expect(digest.count == 16 && !digest.contains("zhangsan"))
        #expect(PeerProfile.digest(gitLabUsername: " ZhangSan ") == digest)
        #expect(PeerProfile.digest(gitLabUsername: "lisi") != digest)
    }

    @Test func messagesCarryAValidAvatarOnly() throws {
        let message = PeerMessage.test(sender: "认真的水獭", avatar: "🦦")
        #expect(try PeerMessage.decode(message.encoded()).from == "🦦 认真的水獭")
        let bad = PeerMessage.test(sender: "a", avatar: "not an emoji")
        #expect(throws: PeerError.invalid) { try PeerMessage.decode(bad.encoded()) }
    }
}
