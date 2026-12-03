import BellCore
import SwiftUI

/// Small tools that each do one thing, one card apiece.
struct ToolboxPage: View {
    /// Read once: the private file changes only with a local build.
    private static let config = ToolboxConfig.load()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                IDConverterCard()
                if let environments = Self.config?.workerLogs?.environments, !environments.isEmpty {
                    WorkerLogCard(environments: environments)
                }
            }
            .padding(BellLayout.inset)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
    }
}
