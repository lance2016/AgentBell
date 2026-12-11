import BellCore
import BellSupport
import SwiftUI

extension View {
    /// For what colleagues send: links inside open only on the web (`ReceivedLink`).
    func webLinksOnly() -> some View {
        environment(\.openURL, OpenURLAction { url in
            guard ReceivedLink.opens(url) else {
                AppLog("links").warning("did not open a received link with scheme \(url.scheme ?? "none")")
                return .discarded
            }
            return .systemAction
        })
    }
}
