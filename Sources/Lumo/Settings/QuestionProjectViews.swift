import AppKit
import BellCore
import BellUI
import SwiftUI

/// 问项目 in Settings › 飞书机器人: the projects people may ask about, and how answers
/// are made. The model is fixed, so it is stated, not chosen.
struct QuestionProjectsSection: View {
    let questions: ProjectQuestions

    @State private var editing: QuestionProjectEditor.Mode?

    var body: some View {
        Section {
            if questions.projects.isEmpty {
                Text("还没有项目。添加后，有「问项目」权限的人才能问").foregroundStyle(.secondary)
            }
            ForEach(questions.projects) { project in
                LabeledContent {
                    Button("编辑…") { editing = .edit(project) }
                } label: {
                    Text(project.name)
                    Text("\((project.path as NSString).abbreviatingWithTildeInPath) · origin/\(project.branch)")
                }
            }
            HStack {
                Spacer()
                Button("添加项目…") { editing = .add }
            }
        } header: {
            Text("问项目")
        } footer: {
            Text("有人问到项目时，\(ProjectQuestion.modelTitle) 在这台 Mac 上读 origin 最新的代码，不碰你的工作目录。答案先发给管理员确认，再回复对方")
        }
        .sheet(item: $editing) { QuestionProjectEditor(questions: questions, mode: $0) }
    }
}

struct QuestionProjectEditor: View {
    enum Mode: Identifiable {
        case add
        case edit(QuestionProject)

        var id: String {
            switch self {
            case .add: "add"
            case .edit(let project): "edit-\(project.name)"
            }
        }

        var project: QuestionProject? {
            if case .edit(let project) = self { project } else { nil }
        }
    }

    let questions: ProjectQuestions
    let mode: Mode

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var path: String
    @State private var branch: String
    @State private var note: String
    @State private var confirmingDelete = false

    init(questions: ProjectQuestions, mode: Mode) {
        self.questions = questions
        self.mode = mode
        let project = mode.project
        _name = State(initialValue: project?.name ?? "")
        _path = State(initialValue: project?.path ?? "")
        _branch = State(initialValue: project?.branch ?? "main")
        _note = State(initialValue: project?.note ?? "")
    }

    private var edited: QuestionProject {
        QuestionProject(name: name.trimmingCharacters(in: .whitespaces), path: path,
                        branch: branch.trimmingCharacters(in: .whitespaces), note: note.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var others: [QuestionProject] {
        questions.projects.filter { $0.name != mode.project?.name }
    }

    var body: some View {
        let problem = edited.problem(among: others)
        SettingsSheet(title: mode.project == nil ? "添加项目" : "编辑项目") {
            Section {
                TextField("项目名", text: $name, prompt: Text("比如 robot，大家提问时这么叫它"))
                LabeledContent {
                    Button("选择…") { if let chosen = chooseFolder() { path = chosen } }
                } label: {
                    Text("本地仓库")
                    Text(path.isEmpty ? "还没选" : (path as NSString).abbreviatingWithTildeInPath)
                }
                TextField("分支", text: $branch, prompt: Text("main"))
                TextField("说明", text: $note, prompt: Text("一句话说这是什么项目，帮模型分清多个项目"))
            } footer: {
                SheetNote("只用这个仓库的 origin 和 Git 数据：每次拉 origin 上这个分支的最新提交，另外检出一份给 Claude 读，用完就删")
            }
            if !path.isEmpty || !name.isEmpty, let problem {
                Section { InlineError(problem) }
            }
        } buttons: {
            if mode.project != nil {
                Button("删除…", role: .destructive) { confirmingDelete = true }
            }
            Spacer()
            Button("取消", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(mode.project == nil ? "添加" : "保存") {
                var projects = questions.projects
                if let index = projects.firstIndex(where: { $0.name == mode.project?.name }) {
                    projects[index] = edited
                } else {
                    projects.append(edited)
                }
                questions.save(projects)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(problem != nil)
        }
        .confirmationDialog("删除「\(mode.project?.name ?? "")」？", isPresented: $confirmingDelete) {
            Button("删除", role: .destructive) {
                if let project = mode.project {
                    questions.save(questions.projects.filter { $0.name != project.name })
                }
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后没人能再问这个项目，本地仓库不受影响")
        }
    }

    private func chooseFolder() -> String? {
        let panel = NSOpenPanel()
        panel.title = "选择项目的本地仓库"
        panel.prompt = "选择"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url.path
    }
}
