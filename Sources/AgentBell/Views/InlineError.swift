import SwiftUI

/// A problem said beside what caused it, marked by a symbol as well as by colour.
struct InlineError: View {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var body: some View {
        Label {
            Text(message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(.rowDetail)
        .foregroundStyle(Color.bellRed)
    }
}
