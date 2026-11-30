import AppKit
import SwiftUI

struct LongAotianArtwork {
    let poses: [DesktopMascotAppearance: NSImage]
    let meetingPose: NSImage

    init?(load: (String) -> NSImage?) {
        guard let meeting = load("meeting") else { return nil }
        var poses: [DesktopMascotAppearance: NSImage] = [:]
        for appearance in DesktopMascotAppearance.allCases {
            guard let pose = load(appearance.rawValue) else { return nil }
            poses[appearance] = pose
        }
        self.poses = poses
        meetingPose = meeting
    }
}

struct LongAotianMotionView: View {
    let pose: NSImage
    let appearance: DesktopMascotAppearance
    let size: CGFloat

    @State private var drift: CGFloat = 0
    @State private var lift: CGFloat = 0
    @State private var tilt = 0.0

    var body: some View {
        Image(nsImage: pose)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .transaction { $0.animation = nil }
            .rotationEffect(.degrees(tilt))
            .offset(x: size * drift, y: size * lift)
            .task {
                switch appearance {
                case .idle:
                    hover(duration: 1.65, drift: 0.012, lift: -0.032, tilt: 2)
                case .working:
                    hover(duration: 0.58, drift: 0.042, lift: -0.021, tilt: -3)
                case .waiting:
                    hover(duration: 1.2, drift: 0, lift: -0.017, tilt: 3)
                case .completed:
                    await react(drift: 0, lift: -0.062, tilt: -5)
                case .failed:
                    await react(drift: -0.042, lift: -0.022, tilt: -7)
                }
            }
    }

    private func hover(duration: Double, drift: CGFloat, lift: CGFloat, tilt: Double) {
        withAnimation(.easeInOut(duration: duration).repeatForever(autoreverses: true)) {
            self.drift = drift
            self.lift = lift
            self.tilt = tilt
        }
    }

    private func react(drift: CGFloat, lift: CGFloat, tilt: Double) async {
        withAnimation(.easeOut(duration: 0.16)) {
            self.drift = drift
            self.lift = lift
            self.tilt = tilt
        }
        do {
            try await Task.sleep(for: .milliseconds(175))
            try Task.checkCancellation()
            withAnimation(MascotMotion.settle) {
                self.drift = 0
                self.lift = 0
                self.tilt = 0
            }
        } catch {
            // The new pose owns its own animation state.
        }
    }
}
