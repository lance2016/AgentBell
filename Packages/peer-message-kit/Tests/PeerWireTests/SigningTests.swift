import Foundation
import Testing
@testable import PeerWire

struct SigningTests {
    private let signer = PeerSigner()

    private func signed(_ text: String, signer: PeerSigner? = nil) throws -> PeerEnvelope {
        let signer = signer ?? self.signer
        let header = PeerHeader(kind: Note.kind, sender: "认真的水獭", avatar: "🦦", senderID: UUID().uuidString,
                                key: signer.publicKey, sentAt: Date(timeIntervalSince1970: 1_800_000_000))
        return try PeerEnvelope.make(Note(text: text), header: header, signer: signer)
    }

    @Test(arguments: ["下午三点对一下接口？", "a/b \"quoted\" \\ back\nslash", "🦦🍊 emoji and 中文"])
    func aSignedMessageReadsBackAsSignedByItsKey(text: String) throws {
        let envelope = try signed(text)
        let read = try PeerEnvelope.read(envelope.data) { $0 == Note.kind }
        #expect(try read.verifiedKey() == signer.publicKey)
        #expect(try read.payload(Note.self) == Note(text: text))
    }

    @Test func aChangedMessageNoLongerVerifies() throws {
        let envelope = try signed("转账 100")
        let tampered = Data(String(decoding: envelope.data, as: UTF8.self).replacingOccurrences(of: "100", with: "900").utf8)
        let read = try PeerEnvelope.read(tampered) { $0 == Note.kind }
        #expect(throws: PeerError.refused("消息没有签名或签名不对", code: .unverified)) { try read.verifiedKey() }
    }

    @Test func anUnsignedMessageOrAnotherKeyDoesNotVerify() throws {
        let header = PeerHeader(kind: Note.kind, sender: "a", senderID: UUID().uuidString)
        let unsigned = try PeerEnvelope.make(Note(text: "hi"), header: header)
        #expect(throws: PeerError.self) { try unsigned.verifiedKey() }

        // Someone else's key named in the header, the signature made with their own.
        let other = PeerSigner()
        var object = try #require(JSONSerialization.jsonObject(with: signed("hi", signer: other).data) as? [String: Any])
        object["key"] = signer.publicKey
        let swapped = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        #expect(throws: PeerError.self) { try PeerEnvelope.read(swapped) { _ in true }.verifiedKey() }
    }

    @Test func aKeyIsKeptAndTheHeaderChecksIt() throws {
        let again = try PeerSigner(rawRepresentation: signer.rawRepresentation)
        #expect(again.publicKey == signer.publicKey)
        #expect(PeerSigner.isPublicKey(signer.publicKey) && !PeerSigner.isPublicKey("abc"))
        #expect(throws: PeerError.invalid) { try PeerSigner(rawRepresentation: Data([1, 2, 3])) }
        var object = try #require(JSONSerialization.jsonObject(with: signed("hi").data) as? [String: Any])
        object["key"] = "not a key"
        let bad = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: PeerError.invalid) { try PeerEnvelope.read(bad) { _ in true } }
    }
}
