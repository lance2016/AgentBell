import AppKit
import SwiftUI

/// Above a page whose own items can belong to a project, such as quick links: which
/// project it shows, 通用 for the items of none, and a way to pick another root folder.
public struct ProjectScopeBar: View {
    let project: String?
    /// Every project worth offering; the one picked is added when it is not among them.
    let projects: [String]
    let select: @MainActor (String?) -> Void
    /// Said instead of the picker while the page shows what is the same in every project.
    let fixedNote: String?

    @Environment(\.presentOpenPanel) private var presentOpenPanel

    public init(project: String?, projects: [String], fixedNote: String? = nil,
                select: @escaping @MainActor (String?) -> Void) {
        self.project = project
        self.projects = projects
        self.fixedNote = fixedNote
        self.select = select
    }

    public var body: some View {
        WorkspaceColumnScope {
            if let fixedNote {
                Label(fixedNote, systemImage: "globe")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("工具范围：\(fixedNote)")
            } else {
                picker
            }
        }
    }

    private var picker: some View {
        let paths = Set(projects + (project.map { [$0] } ?? [])).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        let names = Dictionary(grouping: paths, by: { ($0 as NSString).lastPathComponent })
        return HStack(spacing: 8) {
            Text("个人工具范围").font(.rowDetail).foregroundStyle(.secondary)
            Menu {
                Picker("个人工具范围", selection: Binding(get: { project }, set: { select($0) })) {
                    Label("通用", systemImage: "globe").tag(String?.none)
                    if !paths.isEmpty {
                        Section("项目") {
                            ForEach(paths, id: \.self) { path in
                                let name = (path as NSString).lastPathComponent
                                Text((names[name]?.count ?? 0) > 1 ? (path as NSString).abbreviatingWithTildeInPath : name)
                                    .tag(Optional(path))
                            }
                        }
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Button("选择项目根目录…", systemImage: "folder.badge.plus", action: chooseProject)
            } label: {
                if let project {
                    Label("项目 · \((project as NSString).lastPathComponent)", systemImage: "folder")
                        .lineLimit(1).truncationMode(.middle)
                } else {
                    Label("通用", systemImage: "globe")
                }
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel("个人工具范围")
            .accessibilityValue(project.map { "项目 \(($0 as NSString).lastPathComponent)" } ?? "通用")
            Spacer(minLength: 0)
        }
    }

    private func chooseProject() {
        let picker = NSOpenPanel()
        picker.title = "选择项目根目录"
        picker.prompt = "使用此项目"
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        presentOpenPanel(picker) { urls in
            if let root = urls.first?.standardizedFileURL.path { select(root) }
        }
    }
}
