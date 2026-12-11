import AppKit
import BellUI
import SwiftUI

enum TaskSplitLayout {
    static let defaultWidth = 260.0
    static let step = 24.0

    /// The widest the list may get: 420 in a small window, growing with a large one up
    /// to 560, so a maximised window can show long titles and counts whole.
    static func maxWidth(total: Double) -> Double {
        min(560, max(420, total * 0.35))
    }

    static func clamped(_ width: Double, total: Double) -> Double {
        min(max(width, 200), max(200, min(maxWidth(total: total), total - 370)))
    }

    static func adjusted(_ width: Double, by offset: Double, total: Double) -> Double {
        clamped(clamped(width, total: total) + offset, total: total)
    }
}

/// The hairline between a list and its detail, with a wider grip around it: drag to resize
/// the list, double-click to put it back. Shared by 开发任务 and 需求.
struct SplitDivider: View {
    @Binding var listWidth: Double
    /// The width of the whole split, list and detail.
    let total: CGFloat
    var defaultWidth = TaskSplitLayout.defaultWidth
    /// Such as 任务列表, for VoiceOver.
    let listName: String

    /// The width when the drag began; nil while not dragging.
    @ViewState private var dragStartWidth: Double?
    @ViewState private var hovering = false
    /// Whether this divider pushed the resize cursor and still owes its pop.
    @ViewState private var cursorPushed = false

    private var clampedWidth: Double { TaskSplitLayout.clamped(listWidth, total: Double(total)) }

    var body: some View {
        Rectangle()
            .fill(BellLayout.hairline.opacity(0.6))
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        hovering = inside
                        updateCursor()
                    }
                    .onDisappear {
                        hovering = false
                        dragStartWidth = nil
                        updateCursor()
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                let start = dragStartWidth ?? clampedWidth
                                dragStartWidth = start
                                listWidth = TaskSplitLayout.clamped(start + drag.translation.width, total: Double(total))
                            }
                            .onEnded { _ in
                                dragStartWidth = nil
                                updateCursor()
                            }
                    )
                    .onTapGesture(count: 2) { listWidth = defaultWidth }
                    .help("拖动调整列表宽度，双击恢复")
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(listName)分隔线")
            .accessibilityValue("\(Int(clampedWidth)) 点")
            .accessibilityHint("向上或向下调整列表宽度")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: listWidth = TaskSplitLayout.adjusted(listWidth, by: TaskSplitLayout.step, total: Double(total))
                case .decrement: listWidth = TaskSplitLayout.adjusted(listWidth, by: -TaskSplitLayout.step, total: Double(total))
                @unknown default: break
                }
            }
    }

    /// The resize cursor while over the grip or dragging it: pushed once and popped once,
    /// however the hover and the drag interleave.
    private func updateCursor() {
        let wanted = hovering || dragStartWidth != nil
        guard wanted != cursorPushed else { return }
        if wanted { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        cursorPushed = wanted
    }
}
