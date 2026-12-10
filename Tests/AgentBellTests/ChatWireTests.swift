import Foundation
import PeerChat
import PeerWire
import Testing
@testable import AgentBell
@testable import BellCore

/// The `message` examples in docs/peer-protocol: what copies since 2.26 send as text,
/// read and written by chat now.
struct ChatWireTests {
    private static let examples = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/peer-protocol/examples", isDirectory: true)

    private func example(_ name: String) throws -> Data {
        try Data(contentsOf: Self.examples.appendingPathComponent(name + ".json"))
    }

    private func object(_ data: Data) throws -> NSDictionary {
        try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    @Test(arguments: ["message", "message-without-sender-id"])
    func aTextExampleReadsAndIsWrittenBackTheSame(name: String) throws {
        let data = try example(name)
        let envelope = try PeerEnvelope.read(data) { $0 == ChatText.kind }
        let text = try envelope.payload(ChatText.self)
        let written = try PeerEnvelope.make(text, header: envelope.header, compatibility: PeerMessage.compatibility)
        #expect(try object(written.data) == object(data))
    }

    @Test func theTextExamplesSayWhatTheyAre() throws {
        let envelope = try PeerEnvelope.read(example("message")) { $0 == ChatText.kind }
        #expect(try envelope.payload(ChatText.self).text == "下午三点对一下接口？")
        #expect(envelope.header.senderID == "0B6F3C52-6C1E-4E57-9A43-6D1B2A7F5E10")
        #expect(envelope.header.sentAt == Date(timeIntervalSince1970: 1_796_371_530))
        let older = try PeerEnvelope.read(example("message-without-sender-id")) { $0 == ChatText.kind }
        #expect(older.header.senderID == nil)
    }

    @Test func messagesSitBesideTheToolsInTheSidebarsOrder() {
        #expect(ToolPage.allCases.first == .messages)
        #expect(!ToolPage.tools.contains(.messages) && !ToolPage.tools.contains(.requirements)
            && !ToolPage.tools.contains(.stats) && ToolPage.tools.count == ToolPage.allCases.count - 3)
        #expect(!ToolPage.messages.hasProjectScope)
    }

    @Test func chatTimesReadTheWayAChatSaysThem() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 15)))
        let earlier = now.addingTimeInterval(-3600)
        let yesterday = now.addingTimeInterval(-86_400)
        let lastWeek = now.addingTimeInterval(-6 * 86_400)
        let lastYear = now.addingTimeInterval(-400 * 86_400)
        #expect(ChatTime.short(earlier, now: now, calendar: calendar) == "14:00")
        #expect(ChatTime.short(yesterday, now: now, calendar: calendar) == "昨天")
        #expect(ChatTime.short(lastWeek, now: now, calendar: calendar) == "12月2日")
        #expect(ChatTime.divider(yesterday, now: now, calendar: calendar) == "昨天 15:00")
        #expect(ChatTime.short(lastYear, now: now, calendar: calendar) == "2025年11月3日")
    }
}
