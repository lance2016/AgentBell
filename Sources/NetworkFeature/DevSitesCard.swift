import BellCore
import BellUI
import Observation
import SwiftUI

/// The last check of the developer sites. Shared, so the page keeps it across visits.
@MainActor @Observable
final class DevSitesModel {
    static let shared = DevSitesModel()

    private(set) var results: [String: SiteCheck.Result] = [:]
    private(set) var isChecking = false

    func check() {
        guard !isChecking else { return }
        isChecking = true
        results = [:]
        Task {
            await SiteCheck.checkAll { [weak self] site, result in self?.results[site.host] = result }
            isChecking = false
        }
    }

    var verdict: String? { isChecking ? nil : SiteCheck.verdict(results) }
}

/// Whether the services a developer reaches every day answer, how fast, and which way
/// the system proxy sends each: when Claude Code stalls, this tells the network from
/// the service.
struct DevSitesCard: View {
    private let model = DevSitesModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NetworkCardHeader(title: "开发站点", symbol: "server.rack") {
                Button(model.isChecking ? "检查中…" : "检查", action: model.check)
                    .buttonStyle(.bordered)
                    .disabled(model.isChecking)
                    .fixedSize()
            }
            if let verdict = model.verdict {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verdict).font(.rowTitle)
                    if let route = sharedRoute {
                        Text(Self.sharedLabel(route)).font(.rowMeta).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if model.results.isEmpty && !model.isChecking {
                Text("用 HTTPS 访问 Claude、OpenAI、GitHub、npm、PyPI、Docker Hub，百度做国内对照。按系统代理设置走，和浏览器一样；终端里的工具看环境变量，见下面的代理卡")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SiteCheck.sites) { site in row(site) }
                }
            }
        }
        .toolCard()
    }

    /// The one way every site went, said once above the rows instead of on each.
    private var sharedRoute: SiteCheck.Route? {
        let routes = Set(model.results.values.map(\.route))
        return !model.isChecking && routes.count == 1 ? routes.first : nil
    }

    static func sharedLabel(_ route: SiteCheck.Route) -> String {
        switch route {
        case .direct: "都是直连"
        case .proxy(let address): "都经系统代理 \(address)"
        case .autoConfig: "都由 PAC 文件决定走向"
        }
    }

    private func row(_ site: SiteCheck.Site) -> some View {
        let result = model.results[site.host]
        let graded = result.map { SiteCheck.grade($0.outcome) }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            LampView(kind: graded.map { $0.grade.lamp } ?? (model.isChecking ? .working : .faint))
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(site.name)
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .frame(width: 110, alignment: .leading)
            Text(graded?.summary ?? "检查中…")
                .font(.rowDetail.monospacedDigit())
                .foregroundStyle(graded?.grade == .unreachable ? Color.bellRed : graded == nil ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if sharedRoute == nil, let route = result?.route {
                Text(route.label).font(.rowMeta).foregroundStyle(.secondary).fixedSize()
            }
        }
        .padding(.vertical, 3)
        .help(site.host)
        .accessibilityElement(children: .combine)
    }
}

extension SiteCheck.Grade {
    /// Only a row that needs a look is coloured, as on the proxy card.
    var lamp: LampKind {
        switch self {
        case .reachable: .faint
        case .limited: .waiting
        case .unreachable: .failed
        }
    }
}
