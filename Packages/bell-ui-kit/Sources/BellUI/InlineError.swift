import SwiftUI

/// A problem said beside what caused it, marked by a symbol as well as by colour.
public struct InlineError: View {
    let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var body: some View {
        Label {
            Text(message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(.rowDetail)
        .foregroundStyle(Color.bellRed)
    }
}
