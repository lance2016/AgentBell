import BellCore
import Foundation
import Observation

public struct QuickLink: TemplateTransferItem, Equatable {
    public static let archiveKind = "agentbell.quick-links"
    struct Destination: Codable, Identifiable, Equatable {
        var id = UUID()
        var environment = ""
        var address = ""

        var url: URL? {
            let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let components = URLComponents(string: value),
                  let scheme = components.scheme?.lowercased(), ["https", "http"].contains(scheme),
                  let host = components.host, !host.isEmpty
            else { return nil }
            return components.url
        }

        var label: String {
            if !environment.isEmpty { return environment }
            return url?.host ?? address
        }
    }

    enum Icon: String, Codable, CaseIterable {
        case website, symbol, image

        var label: String {
            switch self {
            case .website: "网站图标"
            case .symbol: "系统图标"
            case .image: "本地图片"
            }
        }
    }

    public var id = UUID()
    var name = ""
    /// ProjectInfo.root, shared by the main checkout and linked worktrees.
    public var project: String?
    var destinations: [Destination] = [Destination()]
    var icon: Icon = .website
    var symbol = "link"
    var iconData: Data?

    var usesEnvironmentButtons: Bool {
        destinations.count > 1 || destinations.first?.environment.isEmpty == false
    }

    var iconURLs: [URL] { destinations.compactMap(\.url) }

    func matchesWebsiteIcon(of other: QuickLink) -> Bool {
        icon == .website && other.icon == .website && iconURLs == other.iconURLs
    }

    public var validated: Self? {
        var link = self
        link.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        for index in link.destinations.indices {
            link.destinations[index].environment = destinations[index].environment.trimmingCharacters(in: .whitespacesAndNewlines)
            link.destinations[index].address = destinations[index].address.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !link.name.isEmpty, !link.destinations.isEmpty, link.destinations.allSatisfy({ $0.url != nil }),
              icon != .image || iconData != nil else { return nil }
        let labels = link.destinations.map { $0.environment.lowercased() }
        if labels.count > 1 {
            guard labels.allSatisfy({ !$0.isEmpty }), Set(labels).count == labels.count else { return nil }
        }
        return link
    }

    /// Why `destination` keeps the link from saving, said beside it in the editor. A blank
    /// address is left unsaid: its prompt already asks for one.
    func problem(with destination: Destination) -> String? {
        let address = destination.address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return nil }
        guard destination.url != nil else { return "网址要以 http:// 或 https:// 开头，并带上域名" }
        guard destinations.count > 1 else { return nil }
        let environment = destination.environment.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if environment.isEmpty { return "有多个网址时，每个都要填环境名" }
        let same = destinations.filter {
            $0.environment.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == environment
        }
        return same.count > 1 ? "环境名重复了" : nil
    }

    public func duplicates(_ other: Self) -> Bool {
        name == other.name && project == other.project
            && destinations.count == other.destinations.count
            && destinations.allSatisfy { destination in
                other.destinations.contains {
                    $0.environment.caseInsensitiveCompare(destination.environment) == .orderedSame
                        && $0.url == destination.url
                }
            }
    }
}

@MainActor
@Observable
public final class QuickLinkStore {
    public private(set) var links: [QuickLink] = []
    private(set) var error: String?
    @ObservationIgnored let file: URL
    /// The saved file could not be read; nothing is written over it until it is reset.
    private(set) var unreadable = false

    init(file: URL = .applicationSupportDirectory.appending(path: "AgentBell/Quick Links.json")) {
        self.file = file
        do {
            links = try JSONDecoder().decode([QuickLink].self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            // No links saved yet.
        } catch {
            unreadable = true
            self.error = "无法读取已保存的快捷链接。"
        }
    }

    @discardableResult
    func save(_ link: QuickLink) -> Bool {
        var updated = links
        if let index = updated.firstIndex(where: { $0.id == link.id }) {
            updated[index] = link
        } else {
            updated.append(link)
        }
        return write(updated)
    }

    func remove(_ id: UUID) -> Bool {
        write(links.filter { $0.id != id })
    }

    /// Keeps the unreadable file beside it under a new name, then starts empty.
    func backUpAndReset() {
        guard unreadable else { return }
        guard StoreBackup.moveAside(file) else {
            error = "没能备份读不了的文件，请在访达中手动移走它"
            return
        }
        unreadable = false
        links = []
        error = nil
    }

    public func importArchive(_ archive: TemplateArchive<QuickLink>, project: String?) throws -> TemplateImportResult {
        let merge = try archive.merge(with: links, project: project)
        if merge.result.added > 0 && !write(merge.items) { throw TemplateArchiveError.cannotSave }
        return merge.result
    }

    private func write(_ updated: [QuickLink]) -> Bool {
        guard !unreadable else { return false }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: file, options: .atomic)
            links = updated
            error = nil
            return true
        } catch {
            self.error = "无法保存快捷链接。"
            return false
        }
    }

    func fetchWebsiteIcon(for link: QuickLink) {
        Task {
            guard let data = await WebsiteIcon.find(in: link.iconURLs),
                  var current = links.first(where: { $0.id == link.id }),
                  current.matchesWebsiteIcon(of: link), current.iconData == nil
            else { return }
            current.iconData = data
            save(current)
        }
    }
}
