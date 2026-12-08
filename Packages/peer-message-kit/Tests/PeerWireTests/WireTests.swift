import Foundation
import Testing
@testable import PeerWire

struct Note: PeerPayload, Equatable {
    static let kind: PeerKindName = "note"
    let text: String

    func validate() throws {
        guard !text.isEmpty else { throw PeerError.invalid }
    }
}

struct Picture: PeerPayload, Equatable {
    static let kind: PeerKindName = "picture"
    static let level = 2
    let caption: String?
}

struct FrameTests {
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
        #expect(PeerFrame.chunkSize < PeerFrame.maxBody)
    }
}

struct EnvelopeTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func object(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func aPayloadSitsFlatBesideTheHeader() throws {
        let header = PeerHeader(kind: Note.kind, sender: "张三", avatar: "🦊", senderID: UUID().uuidString, sentAt: now)
        let envelope = try PeerEnvelope.make(Note(text: "hi"), header: header)
        let fields = try object(envelope.data)
        #expect(fields["text"] as? String == "hi")
        #expect(fields["kind"] as? String == "note")
        #expect(fields["sentAt"] as? String == "2027-01-15T08:00:00Z")
        #expect(fields["attachments"] == nil)
        let read = try PeerEnvelope.read(envelope.data) { $0 == Note.kind }
        #expect(read.header == header)
        #expect(try read.payload(Note.self) == Note(text: "hi"))
    }

    @Test func compatibilityFieldsFillOnlyWhatThePayloadLeavesOut() throws {
        struct Report: PeerPayload {
            static let kind: PeerKindName = "report"
            let report: String
        }
        let note = try PeerEnvelope.make(Note(text: "hi"), header: PeerHeader(kind: Note.kind, sender: "a"),
                                         compatibility: ["report": ""])
        #expect(try object(note.data)["report"] as? String == "")
        let report = try PeerEnvelope.make(Report(report: "r"), header: PeerHeader(kind: Report.kind, sender: "a"),
                                           compatibility: ["report": ""])
        #expect(try object(report.data)["report"] as? String == "r")
    }

    @Test func aVersionThenAKindThenTheHeaderAreChecked() throws {
        let envelope = try PeerEnvelope.make(Note(text: "hi"), header: PeerHeader(kind: Note.kind, sender: "a"))
        var fields = try object(envelope.data)
        #expect(throws: PeerError.unsupportedKind) { try PeerEnvelope.read(envelope.data) { _ in false } }
        fields["version"] = 2
        #expect(throws: PeerError.versionMismatch) {
            try PeerEnvelope.read(JSONSerialization.data(withJSONObject: fields)) { _ in false }
        }
        #expect(throws: PeerError.invalid) { try PeerEnvelope.read(Data("not json".utf8)) { _ in true } }
        for (key, bad) in [("id", "../../x"), ("senderID", "x"), ("sender", "  "), ("avatar", "a")] {
            var broken = try object(envelope.data)
            broken[key] = bad
            #expect(throws: PeerError.invalid) {
                try PeerEnvelope.read(JSONSerialization.data(withJSONObject: broken)) { _ in true }
            }
        }
    }

    @Test func aPayloadIsCheckedAndMustMatchItsKind() throws {
        let empty = try PeerEnvelope.make(Note(text: ""), header: PeerHeader(kind: Note.kind, sender: "a"))
        #expect(throws: PeerError.invalid) { try empty.payload(Note.self) }
        let note = try PeerEnvelope.make(Note(text: "x"), header: PeerHeader(kind: Note.kind, sender: "a"))
        #expect(throws: PeerError.invalid) { try note.payload(Picture.self) }
        #expect(Note.level == 1 && Picture.level == 2)
    }

    @Test func attachmentsAreNamedByTheirDigest() throws {
        let good = PeerAttachment(sha256: String(repeating: "a", count: 64), size: 10, mime: "image/png", role: "image")
        #expect(good.isValid)
        #expect(!PeerAttachment(sha256: "ABC", size: 10, mime: "image/png", role: "image").isValid)
        #expect(!PeerAttachment(sha256: String(repeating: "A", count: 64), size: 10, mime: "image/png", role: "image").isValid)
        #expect(!PeerAttachment(sha256: String(repeating: "a", count: 64), size: 0, mime: "image/png", role: "image").isValid)
        let header = PeerHeader(kind: Picture.kind, sender: "a", attachments: [])
        #expect(header.attachments == nil)
    }
}

struct ReplyTests {
    @Test func repliesCarryAStableCodeBesideTheirReason() throws {
        let refused = PeerReply(PeerError.refused("磁盘满了", code: .notSaved))
        let decoded = try PeerReply.decode(refused.encoded())
        #expect(decoded.error == "磁盘满了" && decoded.refusal == .notSaved)
        #expect(PeerReply(PeerError.unsupportedKind).refusal == .unsupportedKind)
        #expect(PeerReply(PeerError.invalid).error == PeerError.invalid.localizedDescription)
        // Before 2.26 there was no code; a code from a newer copy is kept as it is.
        #expect(try PeerReply.decode(Data(#"{"error":"消息格式不对"}"#.utf8)).refusal == nil)
        #expect(try PeerReply.decode(Data(#"{"error":"x","code":"future_code"}"#.utf8)).refusal == PeerRefusal("future_code"))
        #expect(try PeerReply.decode(PeerReply.ok.encoded()) == .ok)
    }

    @Test func anOlderReceiverIsToldApartFromARefusal() {
        #expect(PeerError.refused(PeerError.invalid.localizedDescription).isFromOlderReceiver)
        #expect(PeerError.refused("x", code: .unsupportedKind).isFromOlderReceiver)
        #expect(PeerError.outdatedReceiver.isFromOlderReceiver)
        #expect(!PeerError.refused(PeerError.invalid.localizedDescription, code: .invalid).isFromOlderReceiver)
        #expect(!PeerError.refused("x", code: PeerRefusal("nudges_off")).isFromOlderReceiver)
        #expect(!PeerError.timeout.isFromOlderReceiver)
    }

    @Test func onlyTroubleOnTheWayIsWorthAnotherTry() {
        #expect(PeerError.timeout.isTransient)
        #expect(PeerError.unreachable("x").isTransient)
        #expect(PeerError.refused("x", code: .unavailable).isTransient)
        #expect(!PeerError.refused("x", code: .blocked).isTransient)
        #expect(!PeerError.invalid.isTransient)
    }
}
