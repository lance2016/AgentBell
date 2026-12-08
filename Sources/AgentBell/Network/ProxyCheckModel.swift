import BellCore
import Observation

/// Which tools go through a proxy, read when the page first opens and on 重新检查, and the
/// last GitHub speed comparison. Shared, so the page keeps both across visits.
@MainActor @Observable
final class ProxyCheckModel {
    static let shared = ProxyCheckModel()

    private(set) var rows: [ProxyAudit.Row] = []
    private(set) var readings: ProxyAudit.Readings?
    private(set) var isReading = false
    private(set) var direct: DownloadSpeed.Result?
    private(set) var proxied: DownloadSpeed.Result?
    /// The proxy the last comparison went through; nil when there was none to try.
    private(set) var comparedProxy: ProxyAudit.Endpoint?
    private(set) var isMeasuring = false

    func readIfNeeded() {
        if readings == nil { read() }
    }

    func read() {
        guard !isReading else { return }
        isReading = true
        Task {
            let found = await ProxyProbes.read()
            readings = found
            rows = ProxyAudit.rows(found)
            isReading = false
        }
    }

    /// Straight first, then through the proxy the system or the terminal uses.
    func compareSpeed() {
        guard !isMeasuring else { return }
        isMeasuring = true
        direct = nil
        proxied = nil
        let system = readings?.system
        let proxy = system?.https ?? system?.http ?? readings.flatMap { ProxyAudit.shellProxy($0.shellVariables) } ?? system?.socks
        let socks = proxy != nil && proxy == system?.socks && system?.https == nil && system?.http == nil
        comparedProxy = proxy
        Task {
            direct = await DownloadSpeed.measure(via: nil)
            if let proxy { proxied = await DownloadSpeed.measure(via: proxy, socks: socks) }
            isMeasuring = false
        }
    }

    var verdict: String? {
        guard !isMeasuring else { return nil }
        return DownloadSpeed.verdict(direct: direct, proxied: proxied)
    }
}
