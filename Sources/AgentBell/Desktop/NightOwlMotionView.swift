import AppKit
import SwiftUI

struct NightOwlArtwork {
    let poses: [DesktopMascotAppearance: NSImage]
    let opening: [NSImage]
    let alternateTypingPose: NSImage?
    let gestureStarts: [DesktopMascotAppearance: NSImage]
    let meetingPose: NSImage?

    init?(load: (String) -> NSImage?) {
        var poses: [DesktopMascotAppearance: NSImage] = [:]
        for appearance in DesktopMascotAppearance.allCases {
            guard let pose = load(appearance.rawValue) else { return nil }
            poses[appearance] = pose
        }
        self.poses = poses

        let opening = ["open-closed", "open-half"].compactMap(load)
        self.opening = opening.count == 2 ? opening : []
        alternateTypingPose = load("type-left")
        var gestures: [DesktopMascotAppearance: NSImage] = [:]
        gestures[.waiting] = load("waiting-start")
        gestures[.completed] = load("completed-start")
        gestureStarts = gestures
        meetingPose = load("meeting")
    }
}

/// Lives only while the desktop is visible and motion is enabled.
struct NightOwlMotionView: View {
    let artwork: NightOwlArtwork
    let pose: NSImage
    let appearance: DesktopMascotAppearance
    let size: CGFloat

    @State private var frame: NSImage?
    @State private var typing = false
    @State private var stretch: CGFloat = 1
    @State private var tilt = 0.0
    @State private var lift: CGFloat = 0

    init(artwork: NightOwlArtwork, pose: NSImage, appearance: DesktopMascotAppearance, size: CGFloat) {
        self.artwork = artwork
        self.pose = pose
        self.appearance = appearance
        self.size = size
        _frame = State(initialValue: appearance == .working ? artwork.opening.first : artwork.gestureStarts[appearance])
    }

    var body: some View {
        ZStack {
            sprite(frame ?? pose)
            if typing, let alternate = artwork.alternateTypingPose {
                sprite(alternate)
                    .mask {
                        // Swap the keyboard area while keeping the head, body and laptop fixed.
                        RoundedRectangle(cornerRadius: size * 0.018)
                            .frame(width: size * 0.35, height: size * 0.18)
                            .position(x: size * 0.443, y: size * 0.60)
                            .blur(radius: size * 0.007)
                    }
            }
        }
        .scaleEffect(x: 1, y: stretch, anchor: .bottom)
        .rotationEffect(.degrees(tilt), anchor: .bottom)
        .offset(y: size * lift)
        .task {
            do {
                switch appearance {
                case .idle:
                    try await breathe()
                case .working:
                    try await work()
                case .waiting, .completed, .failed:
                    try await react()
                }
            } catch {
                // A new appearance or hidden window cancels the previous action.
            }
        }
    }

    private func sprite(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            // Under the breathing's transaction SwiftUI cross-fades the image, keeping a
            // copy at the old size after a resize. The motion is on the effects outside;
            // the picture itself never animates.
            .transaction { $0.animation = nil }
    }

    /// Settling in: a few breaths, then still. Idle says nothing new, so it does not
    /// keep moving at the edge of the eye.
    private func breathe() async throws {
        for _ in 0..<3 {
            withAnimation(.easeInOut(duration: 1.55)) { stretch = 1.025 }
            try await Task.sleep(for: .milliseconds(1550))
            withAnimation(.easeInOut(duration: 1.55)) { stretch = 1 }
            try await Task.sleep(for: .milliseconds(1550))
        }
    }

    private func work() async throws {
        for drawing in artwork.opening {
            frame = drawing
            try await Task.sleep(for: .milliseconds(145))
        }
        frame = nil
        guard artwork.alternateTypingPose != nil else { return }

        while !Task.isCancelled {
            for interval in [100, 130, 95, 155, 110] {
                try await Task.sleep(for: .milliseconds(interval))
                typing = true
                try await Task.sleep(for: .milliseconds(115))
                typing = false
            }
            try await Task.sleep(for: .milliseconds(490))
        }
    }

    private func react() async throws {
        try await Task.sleep(for: .milliseconds(frame == nil ? 35 : 90))
        frame = nil
        switch appearance {
        case .waiting:
            withAnimation(.easeOut(duration: 0.13)) {
                tilt = 4
                lift = -0.022
            }
        case .completed:
            withAnimation(.easeOut(duration: 0.16)) {
                stretch = 1.025
                lift = -0.027
            }
        case .failed:
            withAnimation(.easeOut(duration: 0.09)) {
                tilt = -6
                lift = -0.016
            }
        case .idle, .working:
            return
        }
        try await Task.sleep(for: .milliseconds(170))
        withAnimation(MascotMotion.settle) {
            stretch = 1
            tilt = 0
            lift = 0
        }
    }
}
