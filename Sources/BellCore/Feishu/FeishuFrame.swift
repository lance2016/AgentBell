import Foundation

/// One frame of Feishu's long connection: a protobuf message sent as one binary WebSocket
/// message. The layout follows `pbbp2.proto` in Feishu's official SDKs:
///
///     message Header { required string key = 1; required string value = 2; }
///     message Frame {
///       required uint64 SeqID = 1; required uint64 LogID = 2;
///       required int32 service = 3; required int32 method = 4;
///       repeated Header headers = 5;
///       optional string payload_encoding = 6; optional string payload_type = 7;
///       optional bytes payload = 8; optional string LogIDNew = 9;
///     }
public struct FeishuFrame: Equatable, Sendable {
    public struct Header: Equatable, Sendable {
        public var key: String
        public var value: String

        public init(_ key: String, _ value: String) {
            self.key = key
            self.value = value
        }
    }

    /// `method`: control frames carry ping and pong, data frames carry events and cards.
    public enum Method: Int32, Sendable {
        case control = 0
        case data = 1
    }

    public var seqID: UInt64 = 0
    public var logID: UInt64 = 0
    public var service: Int32 = 0
    public var method: Int32 = 0
    public var headers: [Header] = []
    public var payloadEncoding: String?
    public var payloadType: String?
    public var payload: Data?
    public var logIDNew: String?

    public init(seqID: UInt64 = 0, logID: UInt64 = 0, service: Int32 = 0, method: Int32 = 0,
                headers: [Header] = [], payload: Data? = nil) {
        self.seqID = seqID
        self.logID = logID
        self.service = service
        self.method = method
        self.headers = headers
        self.payload = payload
    }

    public func header(_ key: String) -> String? {
        headers.first { $0.key == key }?.value
    }

    public func intHeader(_ key: String) -> Int? {
        header(key).flatMap { Int($0) }
    }
}

/// The header names and values the long connection uses.
public enum FeishuFrameHeader {
    public static let type = "type"
    public static let messageID = "message_id"
    /// How many parts a large payload was split into; 1 when it was not.
    public static let sum = "sum"
    /// Which part this is, from 0.
    public static let seq = "seq"
    public static let traceID = "trace_id"
    /// How long the client took to handle a data frame, in milliseconds, sent back in the ack.
    public static let bizRT = "biz_rt"

    public static let ping = "ping"
    public static let pong = "pong"
    public static let event = "event"
    public static let card = "card"
}

extension FeishuFrame {
    public struct DecodeError: Error, Equatable {
        public let reason: String
    }

    /// The client's heartbeat. `service` is the `service_id` from the connection URL.
    public static func ping(service: Int32) -> FeishuFrame {
        FeishuFrame(service: service, method: Method.control.rawValue,
                    headers: [Header(FeishuFrameHeader.type, FeishuFrameHeader.ping)])
    }

    /// The answer to a data frame: the same frame with `biz_rt` added and the payload
    /// replaced by `{"code":200}`. Without it Feishu delivers the event again. `data` is
    /// the handler's answer, such as a toast for a button click; Go's `[]byte` makes it base64.
    public func acknowledgement(handledIn milliseconds: Int, code: Int = 200, data: Data? = nil) -> FeishuFrame {
        var frame = self
        frame.headers.append(Header(FeishuFrameHeader.bizRT, String(milliseconds)))
        let body = data.map { #""\#($0.base64EncodedString())""# } ?? "null"
        frame.payload = Data(#"{"code":\#(code),"headers":null,"data":\#(body)}"#.utf8)
        return frame
    }

    // MARK: Encoding

    public func encoded() -> Data {
        var out = Data()
        Protobuf.appendVarintField(1, seqID, to: &out)
        Protobuf.appendVarintField(2, logID, to: &out)
        Protobuf.appendVarintField(3, UInt64(bitPattern: Int64(service)), to: &out)
        Protobuf.appendVarintField(4, UInt64(bitPattern: Int64(method)), to: &out)
        for header in headers {
            var body = Data()
            Protobuf.appendBytesField(1, Data(header.key.utf8), to: &body)
            Protobuf.appendBytesField(2, Data(header.value.utf8), to: &body)
            Protobuf.appendBytesField(5, body, to: &out)
        }
        if let payloadEncoding { Protobuf.appendBytesField(6, Data(payloadEncoding.utf8), to: &out) }
        if let payloadType { Protobuf.appendBytesField(7, Data(payloadType.utf8), to: &out) }
        if let payload { Protobuf.appendBytesField(8, payload, to: &out) }
        if let logIDNew { Protobuf.appendBytesField(9, Data(logIDNew.utf8), to: &out) }
        return out
    }

    // MARK: Decoding

    public init(decoding data: Data) throws {
        self.init()
        var reader = Protobuf.Reader(Array(data))
        while !reader.isAtEnd {
            let (field, wire) = try reader.key()
            switch (field, wire) {
            case (1, 0): seqID = try reader.varint()
            case (2, 0): logID = try reader.varint()
            case (3, 0): service = Int32(truncatingIfNeeded: try reader.varint())
            case (4, 0): method = Int32(truncatingIfNeeded: try reader.varint())
            case (5, 2): headers.append(try Self.header(try reader.bytes()))
            case (6, 2): payloadEncoding = try reader.string()
            case (7, 2): payloadType = try reader.string()
            case (8, 2): payload = Data(try reader.bytes())
            case (9, 2): logIDNew = try reader.string()
            default: try reader.skip(wire)
            }
        }
    }

    private static func header(_ bytes: [UInt8]) throws -> Header {
        var reader = Protobuf.Reader(bytes)
        var header = Header("", "")
        while !reader.isAtEnd {
            let (field, wire) = try reader.key()
            switch (field, wire) {
            case (1, 2): header.key = try reader.string()
            case (2, 2): header.value = try reader.string()
            default: try reader.skip(wire)
            }
        }
        return header
    }
}

/// The few protobuf wire rules the frame needs: varints and length-delimited fields.
enum Protobuf {
    static func appendVarint(_ value: UInt64, to out: inout Data) {
        var value = value
        while value >= 0x80 {
            out.append(UInt8(value & 0x7F) | 0x80)
            value >>= 7
        }
        out.append(UInt8(value))
    }

    static func appendVarintField(_ field: UInt64, _ value: UInt64, to out: inout Data) {
        appendVarint(field << 3, to: &out)
        appendVarint(value, to: &out)
    }

    static func appendBytesField(_ field: UInt64, _ bytes: Data, to out: inout Data) {
        appendVarint(field << 3 | 2, to: &out)
        appendVarint(UInt64(bytes.count), to: &out)
        out.append(bytes)
    }

    struct Reader {
        private let buffer: [UInt8]
        private var index = 0

        init(_ bytes: [UInt8]) {
            self.buffer = bytes
        }

        var isAtEnd: Bool { index >= buffer.count }

        mutating func key() throws -> (field: UInt64, wire: UInt8) {
            let key = try varint()
            return (key >> 3, UInt8(key & 7))
        }

        mutating func varint() throws -> UInt64 {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while true {
                guard index < buffer.count else { throw FeishuFrame.DecodeError(reason: "truncated varint") }
                guard shift < 64 else { throw FeishuFrame.DecodeError(reason: "varint too long") }
                let byte = buffer[index]
                index += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte < 0x80 { return result }
                shift += 7
            }
        }

        mutating func bytes() throws -> [UInt8] {
            let length = try varint()
            guard length <= UInt64(buffer.count - index) else { throw FeishuFrame.DecodeError(reason: "truncated field") }
            let end = index + Int(length)
            defer { index = end }
            return Array(buffer[index..<end])
        }

        mutating func string() throws -> String {
            guard let text = String(bytes: try bytes(), encoding: .utf8) else {
                throw FeishuFrame.DecodeError(reason: "invalid UTF-8")
            }
            return text
        }

        mutating func skip(_ wire: UInt8) throws {
            switch wire {
            case 0: _ = try varint()
            case 1: try advance(8)
            case 2: _ = try bytes()
            case 5: try advance(4)
            default: throw FeishuFrame.DecodeError(reason: "unsupported wire type \(wire)")
            }
        }

        private mutating func advance(_ count: Int) throws {
            guard count <= buffer.count - index else { throw FeishuFrame.DecodeError(reason: "truncated field") }
            index += count
        }
    }
}

/// Puts a payload split over several data frames back together. Parts of one message
/// share its `message_id`; an incomplete message is dropped after `timeout`.
public struct FeishuFragments: Sendable {
    private struct Pending: Sendable {
        var parts: [Data?]
        let startedAt: Date
    }

    private var pending: [String: Pending] = [:]
    private let timeout: TimeInterval

    public init(timeout: TimeInterval = 5) {
        self.timeout = timeout
    }

    /// The whole payload once every part is in; nil while parts are missing.
    public mutating func add(messageID: String, sum: Int, seq: Int, payload: Data, at now: Date = Date()) -> Data? {
        pending = pending.filter { now.timeIntervalSince($0.value.startedAt) < timeout }
        guard sum > 1 else { return payload }
        guard (0..<sum).contains(seq), sum <= 1000 else { return nil }
        var entry = pending[messageID] ?? Pending(parts: Array(repeating: nil, count: sum), startedAt: now)
        guard entry.parts.count == sum else { return nil }
        entry.parts[seq] = payload
        if entry.parts.allSatisfy({ $0 != nil }) {
            pending[messageID] = nil
            return entry.parts.reduce(into: Data()) { $0.append($1!) }
        }
        pending[messageID] = entry
        return nil
    }
}
