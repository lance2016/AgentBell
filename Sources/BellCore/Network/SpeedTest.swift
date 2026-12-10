import BellSupport
import Foundation

/// A speed test with macOS's own `networkQuality`: download and upload at once against
/// Apple's CDN, which has servers in China, and the latency with the line idle and full.
/// It follows the system proxy, so behind one it measures the proxy's line.
public enum SpeedTest {
    public static let command = "networkQuality -c -M 15"

    public struct Result: Sendable, Equatable {
        public let downloadBitsPerSecond: Double
        public let uploadBitsPerSecond: Double
        /// Round trip with nothing else on the line.
        public let idleLatency: Double?
        /// Round trips a minute while the line is full (RPM).
        public let responsiveness: Double?
        /// The Apple server measured against.
        public let endpoint: String?
        public let proxied: Bool

        public init(downloadBitsPerSecond: Double, uploadBitsPerSecond: Double, idleLatency: Double?,
                    responsiveness: Double?, endpoint: String?, proxied: Bool) {
            self.downloadBitsPerSecond = downloadBitsPerSecond
            self.uploadBitsPerSecond = uploadBitsPerSecond
            self.idleLatency = idleLatency
            self.responsiveness = responsiveness
            self.endpoint = endpoint
            self.proxied = proxied
        }

        /// What one round trip takes while the line is full, from the RPM.
        public var loadedLatency: Double? {
            responsiveness.flatMap { $0 > 0 ? 60_000 / $0 : nil }
        }
    }

    public enum Outcome: Sendable, Equatable {
        case measured(Result)
        case failed(String)
    }

    /// Fifteen seconds at most. Cancelling the calling task stops the test.
    public static func run() async throws -> Outcome {
        let output: ProcessOutput
        do {
            output = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/networkQuality"),
                                                 arguments: ["-c", "-M", "15"], timeout: 40)
        } catch is CancellationError {
            throw CancellationError()
        } catch ProcessRunnerError.timedOut {
            return .failed("测速超时")
        } catch {
            return .failed("networkQuality 没能运行：\(error.localizedDescription)")
        }
        if let result = parse(output.standardOutput) { return .measured(result) }
        let reason = output.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(reason.isEmpty ? "测速没有结果，可能没联网" : reason)
    }

    /// `networkQuality -c`'s JSON; nil when it holds no download figure.
    public static func parse(_ data: Data) -> Result? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let download = (object["dl_throughput"] as? NSNumber)?.doubleValue else { return nil }
        let other = object["other"] as? [String: Any]
        let proxy = other?["proxy_state"] as? [String: Any]
        return Result(downloadBitsPerSecond: download,
                      uploadBitsPerSecond: (object["ul_throughput"] as? NSNumber)?.doubleValue ?? 0,
                      idleLatency: (object["base_rtt"] as? NSNumber)?.doubleValue,
                      responsiveness: (object["responsiveness"] as? NSNumber)?.doubleValue,
                      endpoint: object["test_endpoint"] as? String,
                      proxied: ((proxy?["proxied"] as? NSNumber)?.intValue ?? 0) > 0
                          || object["interface_name"] as? String == "lo0")
    }

    /// `61.7 Mbps`, `850 Kbps`: the unit broadband is sold in.
    public static func rate(_ bitsPerSecond: Double) -> String {
        if bitsPerSecond >= 1_000_000_000 { return String(format: "%.2f Gbps", bitsPerSecond / 1_000_000_000) }
        if bitsPerSecond >= 1_000_000 { return String(format: "%.1f Mbps", bitsPerSecond / 1_000_000) }
        return "\(Int((bitsPerSecond / 1000).rounded())) Kbps"
    }

    /// The same speed as a download shows it: `7.7 MB/s`.
    public static func bytesRate(_ bitsPerSecond: Double) -> String {
        DownloadSpeed.label(bitsPerSecond / 8)
    }

    /// One sentence on what the figures mean for everyday work.
    public static func verdict(_ result: Result) -> String {
        let download = result.downloadBitsPerSecond / 1_000_000
        let speed = download >= 100 ? "很快" : download >= 30 ? "够用" : download >= 5 ? "偏慢，大文件和镜像会等一阵" : "很慢"
        var sentence = "下载\(speed)"
        if let loaded = result.loadedLatency, let idle = result.idleLatency, loaded > idle * 4, loaded > 300 {
            sentence += "；一忙起来延迟涨到 \(Int(loaded.rounded())) 毫秒，下载时开会、远程会卡"
        }
        if result.proxied { sentence += "。这次测的是代理那条线路，不是宽带本身" }
        return sentence
    }
}
