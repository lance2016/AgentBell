import AppKit
import SwiftUI

struct FourFiveSixArtwork {
    let poses: [DesktopMascotAppearance: NSImage]
    let typingPose: NSImage?
    let waitingStart: NSImage?
    let meetingPose: NSImage?

    init?(load: (String) -> NSImage?) {
        var poses: [DesktopMascotAppearance: NSImage] = [:]
        for appearance in DesktopMascotAppearance.allCases {
            guard let pose = load(appearance.rawValue) else { return nil }
            poses[appearance] = pose
        }
        self.poses = poses
        typingPose = load("typing")
        waitingStart = load("waiting-start")
        meetingPose = load("meeting")
    }
}

struct FourFiveSixMotionView: View {
    let pose: NSImage
    let typingPose: NSImage?
    let appearance: DesktopMascotAppearance
    let size: CGFloat
    let animates: Bool

    @State private var typing = false
    @State private var stretch: CGFloat = 1
    @State private var tilt = 0.0
    @State private var lift: CGFloat = 0
    @State private var entrance: NSImage?

    init(
        pose: NSImage, artwork: FourFiveSixArtwork, appearance: DesktopMascotAppearance,
        size: CGFloat, animates: Bool
    ) {
        self.pose = pose
        typingPose = artwork.typingPose
        self.appearance = appearance
        self.size = size
        self.animates = animates
        _entrance = State(initialValue: animates && appearance == .waiting ? artwork.waitingStart : nil)
    }

    var body: some View {
        ZStack {
            character
                .scaleEffect(1.12, anchor: UnitPoint(x: 0.47, y: 0.90))
                .scaleEffect(x: 1, y: stretch, anchor: .bottom)
                .rotationEffect(.degrees(tilt), anchor: .bottom)
                .offset(y: size * lift)
            FourFiveSixEffect(appearance: appearance, size: size)
                .scaleEffect(typing ? 1.12 : 1)
                .offset(x: size * CGFloat(tilt) / 150, y: size * (lift - (stretch - 1)))
                .position(
                    x: size * (appearance == .idle ? 0.76 : 0.82),
                    y: size * (appearance == .idle ? 0.25 : 0.28)
                )
        }
        .frame(width: size, height: size)
        .task {
            guard animates else { return }
            do {
                try await play()
            } catch {
                // Switching state or hiding the desktop character cancels playback.
            }
        }
    }

    private var character: some View {
        ZStack {
            sprite(entrance ?? pose)
            if typing, let typingPose {
                sprite(typingPose)
                    .mask {
                        // Keep her face, hair and laptop lid fixed through the typing loop.
                        RoundedRectangle(cornerRadius: size * 0.025)
                            .frame(width: size * 0.16, height: size * 0.105)
                            .position(x: size * 0.50, y: size * 0.78)
                            .blur(radius: size * 0.008)
                    }
            }
        }
    }

    private func sprite(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            // Under the breathing's repeatForever transaction SwiftUI cross-fades the image
            // forever, keeping a copy at the old size after a resize. The motion is on the
            // effects outside; the picture itself never animates.
            .transaction { $0.animation = nil }
    }

    private func play() async throws {
        switch appearance {
        case .idle:
            withAnimation(.easeInOut(duration: 1.65).repeatForever(autoreverses: true)) {
                stretch = 1.022
                tilt = 1.4
            }
        case .working:
            guard typingPose != nil else { return }
            while !Task.isCancelled {
                for interval in [135, 90, 130, 420] {
                    try await Task.sleep(for: .milliseconds(interval))
                    typing = true
                    try await Task.sleep(for: .milliseconds(110))
                    typing = false
                }
            }
        case .waiting:
            try await Task.sleep(for: .milliseconds(115))
            entrance = nil
            withAnimation(.easeOut(duration: 0.16)) { tilt = 4 }
            try await Task.sleep(for: .milliseconds(175))
            withAnimation(.easeInOut(duration: 0.25)) { tilt = 0 }
        case .completed:
            try await Task.sleep(for: .milliseconds(30))
            withAnimation(.easeOut(duration: 0.17)) { lift = -0.055 }
            try await Task.sleep(for: .milliseconds(180))
            withAnimation(MascotMotion.settle) { lift = 0 }
        case .failed:
            try await Task.sleep(for: .milliseconds(30))
            withAnimation(.easeOut(duration: 0.09)) { tilt = -6 }
            try await Task.sleep(for: .milliseconds(95))
            withAnimation(.easeInOut(duration: 0.12)) { tilt = 3 }
            try await Task.sleep(for: .milliseconds(125))
            withAnimation(MascotMotion.settle) { tilt = 0 }
        }
    }
}

private struct FourFiveSixEffect: View {
    let appearance: DesktopMascotAppearance
    let size: CGFloat

    private var style: (symbol: String, tint: Color)? {
        switch appearance {
        case .idle: ("zzz", Color(red: 0.76, green: 0.83, blue: 1))
        case .working: ("chevron.left.forwardslash.chevron.right", Color(red: 0.03, green: 0.62, blue: 0.79))
        case .waiting: ("questionmark", Color(red: 0.90, green: 0.60, blue: 0.12))
        case .completed, .failed: nil
        }
    }

    var body: some View {
        if let style {
            let sleeping = appearance == .idle
            Image(systemName: style.symbol)
                .font(.system(size: size * (sleeping ? 0.145 : 0.165), weight: .bold, design: .rounded))
                .foregroundStyle(style.tint)
                .shadow(
                    color: sleeping ? .black.opacity(0.92) : .white.opacity(0.85),
                    radius: max(0.7, size * 0.009),
                    y: sleeping ? max(0.4, size * 0.004) : 0
                )
        }
    }
}
