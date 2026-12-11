import Network
import Testing
@testable import PeerTransport

struct TransportTests {
    @Test func namesSharedByTwoColleaguesAreToldApart() {
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 1)
        let a = PeerEndpoint(name: "认真的水獭", deviceID: "3F7A-1", avatar: "🦦", endpoint: endpoint)
        let b = PeerEndpoint(name: "认真的水獭", deviceID: "9C2B-2", endpoint: endpoint)
        let c = PeerEndpoint(name: "李四", deviceID: "c", endpoint: endpoint)
        #expect(a.label(among: [a, b, c]) == "🦦 认真的水獭（#3F7A）")
        #expect(c.title(among: [a, b, c]) == "李四")
    }
}
