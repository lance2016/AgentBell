import Foundation
import PeerWire
import Testing
@testable import BellCore

/// The examples in docs/peer-protocol are what goes over the network. A copy in any
/// language that reads and writes them talks to this one, so they change only together
/// with docs/peer-protocol.md.
struct PeerWireTests {
    private static let examples = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/peer-protocol/examples", isDirectory: true)

    private func example(_ name: String) throws -> Data {
        try Data(contentsOf: Self.examples.appendingPathComponent(name + ".json"))
    }

    private func object(_ data: Data) throws -> NSDictionary {
        try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    /// The `message` examples are chat's, checked in AgentBellTests' ChatWireTests.
    @Test(arguments: ["review", "test", "nudge"])
    func anExampleMessageReadsAndIsWrittenBackTheSame(name: String) throws {
        let data = try example(name)
        let message = try PeerMessage.decode(data)
        #expect(try object(message.encoded()) == object(data))
    }

    @Test(arguments: ["reply-kept", "reply-refused"])
    func anExampleReplyReadsAndIsWrittenBackTheSame(name: String) throws {
        let data = try example(name)
        let reply = try PeerReply.decode(data)
        #expect(try object(reply.encoded()) == object(data))
    }

    @Test func theExamplesSayWhatTheyAre() throws {
        let review = try PeerMessage.decode(example("review"))
        #expect(review.kind == .review && review.repository == "demo-web")
        #expect(review.senderID == "0B6F3C52-6C1E-4E57-9A43-6D1B2A7F5E10")
        #expect(try PeerMessage.decode(example("nudge")).head == "d588a1c")
        // Text is chat's now: the inbox does not take it.
        #expect(throws: PeerError.unsupportedKind) { try PeerMessage.decode(example("message")) }
        #expect(try PeerReply.decode(example("reply-kept")) == .ok)
        #expect(try PeerReply.decode(example("reply-refused")).refusal == .nudgesOff)
    }

    @Test func aSenderIDThatIsNotAUUIDIsRefused() throws {
        var object = try #require(JSONSerialization.jsonObject(with: example("review")) as? [String: Any])
        object["senderID"] = "../../x"
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: PeerError.invalid) { try PeerMessage.decode(data) }
    }

    @Test func everyKindThisCopySendsNamesItsDevice() throws {
        let device = UUID().uuidString
        let sent = [
            PeerMessage(kind: .review, sender: "a", repository: nil, report: "r", senderID: device),
            PeerMessage.test(sender: "a", senderID: device),
            PeerMessage.nudge(sender: "a", senderID: device,
                              mergeRequest: "https://gitlab.example.com/group/demo/-/merge_requests/42", title: "t", head: "h"),
        ]
        for message in sent {
            #expect(try PeerMessage.decode(message.encoded()).senderID == device)
        }
    }
}
