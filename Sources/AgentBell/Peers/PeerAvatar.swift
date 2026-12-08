import BellCore
import PeerTransport
import PeerWire
import SwiftUI

/// A person on the network: their emoji on a round tile, the same wherever a colleague
/// or the user appears, from the settings card down to an inbox row.
struct PeerAvatar: View {
    let emoji: String?
    var size: CGFloat = 24

    var body: some View {
        Text(emoji ?? "")
            .font(.system(size: size * 0.56))
            .frame(width: size, height: size)
            .background(Color.primary.opacity(0.07), in: Circle())
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}
