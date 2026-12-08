import BellCore
import Foundation
import Testing

struct TimestampTests {
    static let beijing = TimeZone(identifier: "Asia/Shanghai")!
    static let london = TimeZone(identifier: "Europe/London")!

    @Test(arguments: [
        ("1765200605", Timestamp.Unit.seconds),
        ("1765200605123", .milliseconds),
        ("1765200605123456", .microseconds),
        ("1765200605123456789", .nanoseconds),
    ])
    func numbersTakeTheirUnitFromTheirSize(input: String, unit: Timestamp.Unit) throws {
        let reading = try #require(Timestamp.read(input, timeZone: Self.beijing))
        guard case .unix(let date, let found) = reading else { Issue.record("not a number"); return }
        #expect(found == unit)
        #expect(Int(date.timeIntervalSince1970) == 1_765_200_605)
    }

    @Test func rowsShowSecondsMillisecondsAndZones() throws {
        let date = Date(timeIntervalSince1970: 1_765_200_605.123)
        let rows = Timestamp.rows(for: date, timeZone: Self.beijing)
        #expect(rows.map(\.title) == ["Unix 秒", "Unix 毫秒", "本地时间", "UTC"])
        #expect(rows[0].value == "1765200605")
        #expect(rows[1].value == "1765200605123")
        #expect(rows[2].value == "2025-12-08 21:30:05.123 GMT+8")
        #expect(rows[3].value == "2025-12-08T13:30:05.123Z")
    }

    @Test func anotherZoneAlsoGetsBeijingTime() {
        let rows = Timestamp.rows(for: Date(timeIntervalSince1970: 1_765_200_605), timeZone: Self.london)
        #expect(rows.map(\.title) == ["Unix 秒", "Unix 毫秒", "本地时间", "北京时间", "UTC"])
        #expect(rows[2].value == "2025-12-08 13:30:05 GMT+0")
        #expect(rows[3].value == "2025-12-08 21:30:05 GMT+8")
    }

    @Test func datesWithAZoneKeepIt() throws {
        let reading = try #require(Timestamp.read("2025-12-08T13:30:05Z", timeZone: Self.beijing))
        #expect(reading == .text(Date(timeIntervalSince1970: 1_765_200_605), zoneAssumed: false))
        let spaced = try #require(Timestamp.read("2025-12-08 21:30:05+08:00", timeZone: Self.london))
        #expect(spaced.date == Date(timeIntervalSince1970: 1_765_200_605))
    }

    @Test(arguments: ["2025-12-08 21:30:05", "2025/12/08 21:30:05", "2025-12-08T21:30:05"])
    func datesWithoutAZoneAreReadInTheGivenOne(input: String) throws {
        let reading = try #require(Timestamp.read(input, timeZone: Self.beijing))
        #expect(reading == .text(Date(timeIntervalSince1970: 1_765_200_605), zoneAssumed: true))
    }

    @Test(arguments: ["", "  ", "hello", "2025-13-40", "12:30", "1" + String(repeating: "0", count: 25),
                      String(repeating: "9", count: 400)])
    func otherTextIsNotATime(input: String) {
        #expect(Timestamp.read(input, timeZone: Self.beijing) == nil)
    }
}

struct JWTDecoderTests {
    static func part(_ json: String) -> String {
        Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static let header = #"{"alg":"HS256","typ":"JWT"}"#
    static let payload = #"{"sub":"user-1","name":"Test User","iat":1765200000,"exp":1765203600}"#
    static let token = part(header) + "." + part(payload) + ".c2lnbmF0dXJl"

    @Test func decodesHeaderPayloadAndTimes() throws {
        let decoded = try JWTDecoder.decode(Self.token).get()
        #expect(decoded.algorithm == "HS256")
        #expect(decoded.payload.hasPrefix("{\n  \"sub\": \"user-1\",\n  \"name\": \"Test User\""))
        #expect(decoded.issuedAt == Date(timeIntervalSince1970: 1_765_200_000))
        #expect(decoded.expires == Date(timeIntervalSince1970: 1_765_203_600))
        #expect(decoded.notBefore == nil)
        #expect(decoded.hasSignature)
    }

    @Test func acceptsABearerPrefixAndWhitespace() throws {
        let decoded = try JWTDecoder.decode("  Bearer \(Self.token)\n").get()
        #expect(decoded.algorithm == "HS256")
    }

    @Test func validityFollowsExpAndNbf() throws {
        let decoded = try JWTDecoder.decode(Self.token).get()
        #expect(JWTDecoder.validity(of: decoded, at: Date(timeIntervalSince1970: 1_765_201_000)) == .valid)
        #expect(JWTDecoder.validity(of: decoded, at: Date(timeIntervalSince1970: 1_765_203_600)) == .expired)
        let early = Self.part(Self.header) + "." + Self.part(#"{"nbf":1765300000}"#) + "."
        let notYet = try JWTDecoder.decode(early).get()
        #expect(!notYet.hasSignature)
        #expect(JWTDecoder.validity(of: notYet, at: Date(timeIntervalSince1970: 1_765_200_000)) == .notYetValid)
    }

    @Test func outOfRangeTimesAreLeftOut() throws {
        let token = Self.part(Self.header) + "." + Self.part(#"{"exp":1e999,"iat":1e17,"nbf":1765200000}"#) + "."
        let decoded = try JWTDecoder.decode(token).get()
        #expect(decoded.expires == nil && decoded.issuedAt == nil)
        #expect(decoded.notBefore == Date(timeIntervalSince1970: 1_765_200_000))
    }

    @Test func refusesWhatIsNotAToken() {
        #expect(JWTDecoder.decode("hello") == .failure(.notAToken))
        #expect(JWTDecoder.decode("a.b.c.d.e") == .failure(.encrypted))
        #expect(JWTDecoder.decode("!!!." + Self.part(Self.payload) + ".x") == .failure(.badPart("头部")))
        #expect(JWTDecoder.decode(Self.part(Self.header) + "." + Self.part("[1]") + ".x") == .failure(.badPart("载荷")))
    }
}
