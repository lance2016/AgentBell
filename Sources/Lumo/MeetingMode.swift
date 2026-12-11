import BellCore
import BellSupport
import Foundation
import Observation
import SwiftUI

/// 会议模式: while it is on, nothing reminds or notifies and the bubbles keep out of
/// sight; what comes in meanwhile is shown once it ends (`HeldNotices`). Started from the
/// right-click menu, Settings › 通知 or its shortcut, for a length or until ended; a restart
/// keeps it, and the menu bar icon shows it.
@MainActor
@Observable
final class MeetingMode {
    static let shared = MeetingMode()

    private static let untilKey = "meeting.until"
    /// What it is for, wherever it is offered.
    static let explanation = "开会时用：通知和定时提醒先攒着，散会后再给你看"

    /// When it ends by itself, `distantFuture` for one only you end; nil while off.
    private(set) var until: Date?
    /// The meeting is over; the notifier shows what it held.
    @ObservationIgnored var onEnd: (() -> Void)?
    @ObservationIgnored private var timer: Task<Void, Never>?

    var isOn: Bool { until != nil }

    private init() {
        let saved = UserDefaults.standard.double(forKey: Self.untilKey)
        guard saved > 0 else { return }
        let date = Date(timeIntervalSince1970: saved)
        if date > Date() {
            until = date
            scheduleEnd()
        } else {
            UserDefaults.standard.removeObject(forKey: Self.untilKey)
        }
    }

    func start(_ length: MeetingLength) {
        let end = length.end(from: Date())
        AppLog("meeting").info("meeting mode on until \(end == .distantFuture ? "ended by hand" : end.formatted(date: .omitted, time: .shortened))")
        until = end
        UserDefaults.standard.set(end.timeIntervalSince1970, forKey: Self.untilKey)
        scheduleEnd()
    }

    func end() {
        guard until != nil else { return }
        AppLog("meeting").info("meeting mode off")
        timer?.cancel()
        timer = nil
        until = nil
        UserDefaults.standard.removeObject(forKey: Self.untilKey)
        onEnd?()
    }

    /// "15:30" when it ends by itself; nil for one only you end.
    var endText: String? {
        guard let until, until != .distantFuture else { return nil }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: until)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// The continuous clock keeps counting while the Mac sleeps, so it still ends on time.
    private func scheduleEnd() {
        timer?.cancel()
        guard let until, until != .distantFuture else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.end()
        }
    }
}

/// Settings › 通知: 会议模式 within reach of the keyboard, beside the right-click menu and
/// its shortcut.
struct MeetingModeRow: View {
    private let meeting = MeetingMode.shared

    var body: some View {
        LabeledContent {
            if meeting.isOn {
                Button("结束会议模式") { meeting.end() }
            } else {
                Menu("开始") {
                    ForEach(MeetingLength.allCases, id: \.self) { length in
                        Button(length.title) { meeting.start(length) }
                    }
                }
                .fixedSize()
            }
        } label: {
            if meeting.isOn {
                Text(meeting.endText.map { "会议模式中，\($0) 自动结束" } ?? "会议模式中，直到手动结束")
            } else {
                Text("会议模式")
            }
            Text(MeetingMode.explanation)
        }
    }
}
