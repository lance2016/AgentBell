import BellCore
import Foundation
import Testing

/// Vectors come from robot's `uuid_base62` / `decode_base62_to_uuid` (shortuuid 1.0.13).
struct Base62IDTests {
    static let vectors: [(uuid: String, code: String)] = [
        ("d19dcc68-566e-45e3-a800-3d6d36f7b26c", "6NXVe8QwQs6knf0G5PO1oS"),
        ("00000000-0000-0000-0000-000000000000", "0000000000000000000000"),
        ("ffffffff-ffff-ffff-ffff-ffffffffffff", "7n42DGM5Tflk9n8mt7Fhc7"),
        ("00000000-0000-0000-0000-00000000003e", "0000000000000000000010"),
        ("7c9e6679-7425-40de-944b-e07fc1f90ae7", "3n9R8RlRyqVJBUQUv6toL1"),
    ]

    @Test(arguments: vectors)
    func encodesAndDecodesLikeRobot(uuid: String, code: String) throws {
        let id = try #require(UUID(uuidString: uuid))
        #expect(Base62ID.encode(id, prefix: "scope") == "scope-\(code)")
        #expect(Base62ID.encode(id, prefix: "") == code)
        #expect(Base62ID.decode("scope-\(code)") == .init(prefix: "scope", uuid: id))
        #expect(Base62ID.decode(code) == .init(prefix: nil, uuid: id))
    }

    @Test func shortCodesAreLeftPaddedLikeShortuuid() {
        #expect(Base62ID.decode("10")?.uuid == UUID(uuidString: "00000000-0000-0000-0000-00000000003e"))
    }

    @Test func prefixesWithUnderscoresSplitAtTheLastSeparator() {
        let decoded = Base62ID.decode("evidence_merge_log-6NXVe8QwQs6knf0G5PO1oS")
        #expect(decoded?.prefix == "evidence_merge_log")
        #expect(decoded?.uuid == UUID(uuidString: "d19dcc68-566e-45e3-a800-3d6d36f7b26c"))
    }

    @Test func rejectsBadCharactersOverflowAndEmptyCodes() {
        #expect(Base62ID.decode("scope-6NXVe8QwQs6knf0G5PO1o_") == nil)
        #expect(Base62ID.decode("7n42DGM5Tflk9n8mt7Fhc8") == nil)
        #expect(Base62ID.decode("00000000000000000000000") == nil)
        #expect(Base62ID.decode("scope-") == nil)
        #expect(Base62ID.decode("") == nil)
    }

    @Test func convertPicksTheDirectionFromTheInput() {
        let id = UUID(uuidString: "d19dcc68-566e-45e3-a800-3d6d36f7b26c")!
        #expect(Base62ID.convert("  D19DCC68-566E-45E3-A800-3D6D36F7B26C\n", prefix: " scope ")
            == .encoded("scope-6NXVe8QwQs6knf0G5PO1oS"))
        #expect(Base62ID.convert("scope-6NXVe8QwQs6knf0G5PO1oS", prefix: "session")
            == .decoded(.init(prefix: "scope", uuid: id)))
        #expect(Base62ID.convert("not an id", prefix: "scope") == nil)
    }
}
