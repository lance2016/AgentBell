import CoreGraphics
import Foundation

/// How a bubble behaves follows from what it says. A new kind of notice is one case in
/// each of these; the queue and the bubbles read nothing else.
extension Notice.Kind {
    /// Seconds of attention before the bubble fades on its own; nil stays until the
    /// session moves on or the bubble is put away. Only news that asks nothing fades.
    public var bubbleLifetime: TimeInterval? {
        switch self {
        case .done: 12
        case .lightReminder: 30
        case .message: 60
        case .waiting, .failed, .reminder: nil
        }
    }

    /// A recurring nudge can't sit behind a sticky bubble and return much later.
    /// Unlike its hover/visibility timer, this is a hard elapsed-time limit.
    public var maxQueuedAge: TimeInterval? { self == .lightReminder ? 60 : nil }

    /// The higher stays when the stack is full, and leads it while folded. A reminder
    /// never fades, yet a question a session is stuck on matters more; news from someone
    /// comes after both; one said in passing gives way to anything.
    public var bubbleRank: Int {
        switch self {
        case .lightReminder: 0
        case .done: 1
        case .message: 2
        case .reminder: 3
        case .waiting, .failed: 4
        }
    }

    /// Can be put off for `BubbleQueue.snooze` and come back.
    public var snoozes: Bool { self == .reminder }
}

/// The bubbles beside the desktop icon: what the system notifications say, newest on top.
public struct BubbleQueue: Equatable, Sendable {
    public static let limit = 3
    /// What is left once the pointer leaves a fading bubble it rested on.
    public static let lingerAfterHover: TimeInterval = 4
    /// How long 稍后提醒 puts a reminder off.
    public static let snooze: TimeInterval = 10 * 60

    public private(set) var items: [Notice] = []

    public init() {}

    /// What no longer fits, for the caller to say another way.
    @discardableResult
    public mutating func apply(_ changes: Notices.Changes) -> [Notice] {
        var dropped: [Notice] = []
        if changes.redactQueued { items = items.map { $0.redacted() } }
        items.removeAll { changes.withdraw.contains($0.id) }
        for notice in changes.post {
            // One bubble per session: its latest news.
            items.removeAll { $0.session == notice.session }
            items.insert(notice, at: 0)
        }
        while items.count > Self.limit, let lowest = items.map(\.kind.bubbleRank).min(),
              let index = items.lastIndex(where: { $0.kind.bubbleRank == lowest }) {
            // The oldest of what matters least.
            dropped.append(items.remove(at: index))
        }
        return dropped
    }

    public mutating func remove(_ id: String) {
        items.removeAll { $0.id == id }
    }

    /// The one bubble shown while the stack is folded: the newest of the highest rank.
    public var lead: Notice? {
        guard let top = items.map(\.kind.bubbleRank).max() else { return nil }
        return items.first { $0.kind.bubbleRank == top }
    }

    /// What is on screen: every bubble when opened out, otherwise only the lead. One
    /// folded away behind it has not been seen yet.
    public func shown(all: Bool) -> [Notice] {
        all ? items : lead.map { [$0] } ?? []
    }
}

public enum DesktopEdge: String, CaseIterable, Sendable {
    case left, right
}

/// The preferred dock is not the current screen. During a disconnect the pet can
/// move temporarily without forgetting this normalized location.
public struct DesktopDockAnchor: Equatable, Sendable {
    public let edge: DesktopEdge
    public let display: UInt32
    public let stableDisplay: String?
    public let verticalFraction: Double?

    public init(edge: DesktopEdge, display: UInt32, stableDisplay: String?, verticalFraction: Double?) {
        self.edge = edge
        self.display = display
        self.stableDisplay = stableDisplay
        self.verticalFraction = verticalFraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
    }

    public func matches(display: UInt32, stableDisplay: String?) -> Bool {
        if let preferred = self.stableDisplay { return preferred == stableDisplay }
        return self.display == display
    }

    public static func fraction(for y: CGFloat, side: CGFloat, visible: CGRect) -> Double {
        let travel = max(0, visible.height - side)
        return travel > 0 ? Double(min(1, max(0, (y - visible.minY) / travel))) : 0
    }

    public func y(fallback: CGFloat, side: CGFloat, visible: CGRect) -> CGFloat {
        guard let verticalFraction else { return fallback }
        return visible.minY + CGFloat(verticalFraction) * max(0, visible.height - side)
    }
}

/// Where an icon left away from the edges sits, relative to its display, so it can go
/// back there once a display that was unplugged comes back.
public struct DesktopFreeAnchor: Equatable, Sendable {
    public let display: UInt32
    public let stableDisplay: String?
    public let x: Double
    public let y: Double

    public init(display: UInt32, stableDisplay: String?, x: Double, y: Double) {
        self.display = display
        self.stableDisplay = stableDisplay
        self.x = x.isFinite ? min(1, max(0, x)) : 1
        self.y = y.isFinite ? min(1, max(0, y)) : 0
    }

    public init(icon: CGRect, display: UInt32, stableDisplay: String?, visible: CGRect) {
        let travelX = max(0, visible.width - icon.width)
        let travelY = max(0, visible.height - icon.height)
        self.init(display: display, stableDisplay: stableDisplay,
                  x: travelX > 0 ? Double((icon.minX - visible.minX) / travelX) : 0,
                  y: travelY > 0 ? Double((icon.minY - visible.minY) / travelY) : 0)
    }

    public func matches(display: UInt32, stableDisplay: String?) -> Bool {
        if let preferred = self.stableDisplay { return preferred == stableDisplay }
        return self.display == display
    }

    public func origin(size: CGSize, visible: CGRect) -> CGPoint {
        CGPoint(x: visible.minX + CGFloat(x) * max(0, visible.width - size.width),
                y: visible.minY + CGFloat(y) * max(0, visible.height - size.height))
    }
}

/// Where the desktop icon and its bubbles sit, in screen coordinates (origin bottom left).
public enum DesktopPlacement {
    static let margin: CGFloat = 24

    /// The bottom right of the screen's usable area, clear of the Dock.
    public static func defaultOrigin(size: CGSize, visible: CGRect) -> CGPoint {
        CGPoint(x: visible.maxX - size.width - margin, y: visible.minY + margin)
    }

    /// Keep the edge nearest the corresponding side of the screen in place.
    public static func resizedIcon(_ frame: CGRect, to size: CGSize, visible: CGRect) -> CGRect {
        let x = frame.midX > visible.midX ? frame.maxX - size.width : frame.minX
        let y = frame.midY > visible.midY ? frame.maxY - size.height : frame.minY
        let maxX = max(visible.minX, visible.maxX - size.width)
        let maxY = max(visible.minY, visible.maxY - size.height)
        return CGRect(x: min(max(x, visible.minX), maxX), y: min(max(y, visible.minY), maxY),
                      width: size.width, height: size.height)
    }

    /// Called on drop. A side occupied by the Dock or connected to another display
    /// at the mascot's height is not a place to tuck the icon.
    public static func dockingEdge(
        for icon: CGRect, screen: CGRect, visible: CGRect, neighbors: [CGRect]
    ) -> DesktopEdge? {
        let snapDistance: CGFloat = 12
        return DesktopEdge.allCases.first { edge in
            let close = switch edge {
            case .left: icon.minX <= visible.minX + snapDistance && icon.maxX > visible.minX
            case .right: icon.maxX >= visible.maxX - snapDistance && icon.minX < visible.maxX
            }
            return close && canDock(edge, icon: icon, screen: screen, visible: visible, neighbors: neighbors)
        }
    }

    public static func canDock(
        _ edge: DesktopEdge, icon: CGRect, screen: CGRect, visible: CGRect, neighbors: [CGRect]
    ) -> Bool {
        let x = edge == .left ? screen.minX : screen.maxX
        let usableX = edge == .left ? visible.minX : visible.maxX
        guard abs(x - usableX) <= 1 else { return false }
        return !neighbors.contains { neighbor in
            let facingX = edge == .left ? neighbor.maxX : neighbor.minX
            return abs(x - facingX) <= 1 && neighbor.minY < icon.maxY && neighbor.maxY > icon.minY
        }
    }

    public static func dockedIcon(
        _ edge: DesktopEdge, size: CGFloat, y: CGFloat, visible: CGRect,
        expanded: Bool, needsAttention: Bool, peeking: Bool = false
    ) -> CGRect {
        let fraction: CGFloat = switch (expanded, needsAttention, peeking) {
        case (true, false, true): 0.55
        case (true, _, _): 1
        case (false, true, _): 0.66
        case (false, false, _): 0.48
        }
        let width = min((size * fraction).rounded(.up), visible.width)
        let height = min(size, visible.height)
        return CGRect(
            x: edge == .left ? visible.minX : visible.maxX - width,
            y: min(max(y, visible.minY), visible.maxY - height),
            width: width, height: height
        )
    }

    /// Eyes look towards nearby points and gradually return to center at the edge of range.
    /// Converts the vertical direction from screen coordinates to SwiftUI offsets.
    public static func mascotGaze(pointer: CGPoint, icon: CGRect, tuckedAt edge: DesktopEdge? = nil) -> CGSize {
        // The single visible eye is about a tenth of the uncropped width off center.
        let eyeOffset: CGFloat = switch edge {
        case .left: 0.10
        case .right: -0.10
        case nil: 0
        }
        let dx = pointer.x - (icon.midX + icon.width * eyeOffset)
        let dy = pointer.y - (icon.minY + icon.height * 0.40)
        let distance = hypot(dx, dy)
        let range = max(92, icon.width * 1.4)
        let strength = min(1, max(0, (range - distance) / (range * 0.48)))
        let distanceForFullTurn = max(distance, icon.width * 0.36, 1)
        return CGSize(width: icon.width * 0.085 * dx / distanceForFullTurn * strength,
                      height: -icon.height * 0.062 * dy / distanceForFullTurn * strength)
    }

    /// The bubbles sit on the side of the icon facing the middle of the screen.
    public static func bubblesGoLeft(icon: CGRect, visible: CGRect) -> Bool {
        icon.midX > visible.midX
    }

    /// Position the visible tail beside the artwork, excluding transparent window padding.
    public static func bubbleLayout(
        size: CGSize, icon: CGRect, visible: CGRect, artworkInset: CGFloat, shadowMargin: CGFloat
    ) -> (frame: CGRect, tailLevel: CGFloat) {
        let spacing = shadowMargin + artworkInset - 4
        let x = bubblesGoLeft(icon: icon, visible: visible) ? icon.minX + spacing - size.width : icon.maxX - spacing
        let anchorY = icon.maxY - icon.height * 0.59
        let tipFromTop = min(shadowMargin + 36, size.height / 2)
        let y = anchorY + tipFromTop - size.height
        let frame = CGRect(
            x: max(visible.minX, min(x, visible.maxX - size.width)),
            y: max(visible.minY, min(y, visible.maxY - size.height)),
            width: size.width,
            height: size.height
        )
        return (frame, frame.maxY - anchorY)
    }
}
