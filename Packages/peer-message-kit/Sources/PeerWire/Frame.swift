import Foundation

/// A frame is a 4-byte big-endian length, then that many bytes: a JSON object, or a
/// piece of an attachment.
public enum PeerFrame {
    public static let headerSize = 4
    public static let maxBody = 1 << 20
    /// The size attachments are cut into. Well under `maxBody`, so a frame never grows
    /// past what a copy from before attachments accepts.
    public static let chunkSize = 256 << 10

    public static func encode(_ body: Data) throws -> Data {
        guard !body.isEmpty, body.count <= maxBody else { throw PeerError.tooLarge }
        var length = UInt32(body.count).bigEndian
        return Data(bytes: &length, count: headerSize) + body
    }

    /// The length the header announces, or nil when it is empty or over the limit.
    public static func bodyLength(_ header: Data) -> Int? {
        guard header.count == headerSize else { return nil }
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        return length > 0 && length <= maxBody ? length : nil
    }
}

/// How JSON is written on the wire and in the files beside it: ISO 8601 dates, sorted
/// keys, so the same value is always the same text.
public enum PeerJSON {
    public static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    public static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// Something frames go over: a network connection, or a pipe in tests.
public protocol PeerFrameChannel: Sendable {
    func readFrame() async throws -> Data
    func writeFrame(_ body: Data) async throws
}

/// Two channels joined back to back, for tests of anything that speaks frames.
public enum PeerPipe {
    public static func pair() -> (PeerFrameChannel, PeerFrameChannel) {
        let aToB = Queue()
        let bToA = Queue()
        return (End(incoming: bToA, outgoing: aToB), End(incoming: aToB, outgoing: bToA))
    }

    /// Frames written and not yet read, and a reader waiting for the next one.
    final class Queue: @unchecked Sendable {
        private let lock = NSLock()
        private var frames: [Data] = []
        private var reader: CheckedContinuation<Data, Error>?

        func put(_ frame: Data) {
            let waiting: CheckedContinuation<Data, Error>? = lock.withLock {
                if let reader {
                    self.reader = nil
                    return reader
                }
                frames.append(frame)
                return nil
            }
            waiting?.resume(returning: frame)
        }

        func take() async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                let ready: Data? = lock.withLock {
                    if !frames.isEmpty { return frames.removeFirst() }
                    reader = continuation
                    return nil
                }
                if let ready { continuation.resume(returning: ready) }
            }
        }
    }

    final class End: PeerFrameChannel, @unchecked Sendable {
        private let incoming: Queue
        private let outgoing: Queue

        init(incoming: Queue, outgoing: Queue) {
            self.incoming = incoming
            self.outgoing = outgoing
        }

        func readFrame() async throws -> Data {
            try await incoming.take()
        }

        func writeFrame(_ body: Data) async throws {
            _ = try PeerFrame.encode(body)
            outgoing.put(body)
        }
    }
}
