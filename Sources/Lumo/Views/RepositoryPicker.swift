import BellCore
import SwiftUI

/// Which repository an issue or memo is about, for a task over several: 通用 for the
/// whole task, or one of them. A task with one repository has no such choice.
struct RepositoryPicker: View {
    let repositories: [String]
    @Binding var selection: String?

    var body: some View {
        Picker("仓库", selection: $selection) {
            Text("通用").tag(String?.none)
            ForEach(repositories, id: \.self) { Text($0).tag(Optional($0)) }
        }
        .pickerStyle(.menu)
        .fixedSize()
        .help("这条记录是关于哪个仓库的；通用表示整个任务都相关")
    }
}

extension DevTask {
    /// The repositories an issue or memo can be about; empty when there is nothing to choose.
    var repositoryChoices: [String] { spansRepositories ? repositories : [] }
}
