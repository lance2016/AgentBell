import CoreGraphics
import Foundation

/// Recognizes deliberate back-and-forth motion across the mascot's head.
public struct TerminalPointerGesture {
    private struct Stroke {
        var anchor: CGFloat
        let beganAt: TimeInterval
        var direction: CGFloat = 0
    }

    private var stroke: Stroke?

    public var strokeDirection: CGFloat { stroke?.direction ?? 0 }

    public init() {}

    public mutating func leave() {
        stroke = nil
    }

    /// Positions are normalized to the full mascot, with the origin at the top left.
    public mutating func update(at time: TimeInterval, position: CGPoint) -> Bool {
        guard CGRect(x: 0.20, y: 0.14, width: 0.60, height: 0.31).contains(position) else {
            stroke = nil
            return false
        }
        guard var current = stroke, time - current.beganAt <= 1 else {
            stroke = Stroke(anchor: position.x, beganAt: time)
            return false
        }
        let distance = position.x - current.anchor
        guard abs(distance) >= 0.16 else { return false }
        let direction: CGFloat = distance > 0 ? 1 : -1
        if current.direction != 0, current.direction != direction {
            stroke = nil
            return true
        }
        current.anchor = position.x
        current.direction = direction
        stroke = current
        return false
    }
}
