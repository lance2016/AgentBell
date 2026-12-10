import BellCore
import BellUI
import Observation
import SwiftUI

/// The speed test running or last finished. Shared, so a test keeps going when the
/// page is left and its result is there on return.
@MainActor @Observable
final class SpeedTestModel {
    static let shared = SpeedTestModel()

    private(set) var outcome: SpeedTest.Outcome?
    private(set) var isRunning = false
    private var task: Task<Void, Never>?

    func start() {
        guard !isRunning else { return }
        isRunning = true
        outcome = nil
        task = Task {
            let finished = try? await SpeedTest.run()
            guard !Task.isCancelled else { return }
            outcome = finished
            isRunning = false
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        isRunning = false
    }
}

/// Download, upload and latency from macOS's own networkQuality, against Apple's CDN.
/// Only on request: a test moves a few hundred megabytes.
struct SpeedTestCard: View {
    private let model = SpeedTestModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NetworkCardHeader(title: "测速", symbol: "speedometer") {
                if model.isRunning {
                    Button("停止", action: model.stop)
                        .buttonStyle(.bordered)
                        .fixedSize()
                } else {
                    Button("开始测速", action: model.start)
                        .buttonStyle(.bordered)
                        .fixedSize()
                }
            }
            if model.isRunning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在同时测下载和上传，最多 15 秒…").font(.rowDetail).foregroundStyle(.secondary)
                }
            } else if let outcome = model.outcome {
                result(outcome)
            } else {
                Text("用 macOS 自带的 networkQuality 向苹果的测速服务器测，国内有节点。最多 15 秒，会用掉几百 MB 流量。开着代理时测的是代理线路")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toolCard()
    }

    @ViewBuilder private func result(_ outcome: SpeedTest.Outcome) -> some View {
        switch outcome {
        case .measured(let result):
            Text(SpeedTest.verdict(result)).font(.rowTitle).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                InfoRow(title: "下载", value: Self.speed(result.downloadBitsPerSecond))
                InfoRow(title: "上传", value: Self.speed(result.uploadBitsPerSecond))
                if let idle = result.idleLatency {
                    InfoRow(title: "空闲延迟", value: NetworkDiagnosis.milliseconds(idle))
                }
                if let loaded = result.loadedLatency {
                    InfoRow(title: "满载延迟", value: NetworkDiagnosis.milliseconds(loaded),
                            note: "下载和上传跑满时，一次往返要多久；比空闲时高很多说明网一忙就卡")
                }
                if let endpoint = result.endpoint {
                    InfoRow(title: "测速服务器", value: endpoint + (result.proxied ? "（经代理）" : ""))
                }
            }
        case .failed(let reason):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LampView(kind: .failed)
                Text("测速失败：\(reason)")
                    .font(.rowDetail)
                    .foregroundStyle(Color.bellRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// `61.7 Mbps（约 7.3 MB/s）`: the line's unit, then what a download shows.
    static func speed(_ bitsPerSecond: Double) -> String {
        "\(SpeedTest.rate(bitsPerSecond))（约 \(SpeedTest.bytesRate(bitsPerSecond))）"
    }
}
