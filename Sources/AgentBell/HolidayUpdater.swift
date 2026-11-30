import BellCore
import Foundation
import Observation
import os

/// Keeps China's holiday schedule current for 工作日 reminders: years the app does not
/// ship are downloaded from the `chinese-days` package (a file under 2 KB a year, nothing
/// about the user is sent) and kept in `holidays.json`. On its own it looks once a day,
/// and only for missing years; the button in Settings fetches this year and the next again.
@MainActor
@Observable
final class HolidayUpdater {
    enum State: Equatable {
        case idle
        case checking
        /// Why, in words for the user.
        case failed(String)
    }

    private(set) var calendar: HolidayCalendar
    private(set) var state: State = .idle

    /// The China mirror first, then a global CDN; both serve the package's latest release.
    private static let sources = [
        "https://registry.npmmirror.com/chinese-days/latest/files/dist/years/",
        "https://cdn.jsdelivr.net/npm/chinese-days/dist/years/",
    ]
    /// A year file is under 2 KB; anything far larger is not one.
    private static let maxBytes = 64 * 1024
    private static var file: URL { BellPaths.supportDirectory.appendingPathComponent("holidays.json") }

    /// What was downloaded, as the files came, by year; and the day missing years were
    /// last looked up, so that happens once a day.
    private struct Saved: Codable {
        var years: [String: String] = [:]
        var checkedOn: String?
    }

    @ObservationIgnored private var saved: Saved
    /// After a failed download it is tried again on its own an hour later; the button any time.
    @ObservationIgnored private var failedAt: Date?
    private static let retryAfter: TimeInterval = 3600
    @ObservationIgnored private let log = Logger(subsystem: "com.agentbell.AgentBell", category: "holidays")

    init() {
        saved = SavedState.load(Saved.self, from: Self.file) ?? Saved()
        calendar = Self.calendar(saved)
    }

    /// With `force`, this year and the next are fetched again even when known.
    func refresh(force: Bool = false, now: Date = Date()) async {
        guard state != .checking else { return }
        let today = Self.dayText(now)
        if !force && saved.checkedOn == today { return }
        if !force, let failedAt, now.timeIntervalSince(failedAt) < Self.retryAfter { return }
        let year = Calendar.current.component(.year, from: now)
        let years = force ? [year, year + 1] : calendar.missingYears(now: now)
        guard !years.isEmpty else { return }
        state = .checking
        var next = saved
        do {
            for year in years {
                if let text = try await Self.download(year) { next.years[String(year)] = text }
            }
        } catch {
            log.error("holiday download failed: \(String(describing: error), privacy: .public)")
            state = .failed("下载失败，请检查网络后重试")
            failedAt = now
            return
        }
        next.checkedOn = today
        do {
            try SavedState.save(next, to: Self.file)
        } catch {
            log.error("saving holidays failed: \(String(describing: error), privacy: .public)")
        }
        saved = next
        calendar = Self.calendar(next)
        state = .idle
        failedAt = nil
        log.notice("holidays checked \(years, privacy: .public), last year \(self.calendar.lastYear ?? 0, privacy: .public)")
    }

    /// The year's file, checked to be that year's; nil when it is not published yet.
    private static func download(_ year: Int) async throws -> String? {
        var lastError: Error = URLError(.badServerResponse)
        for source in sources {
            guard let url = URL(string: "\(source)\(year).json") else { continue }
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 15
                let (data, response) = try await URLSession.shared.data(for: request)
                switch (response as? HTTPURLResponse)?.statusCode {
                case 200 where data.count <= maxBytes:
                    _ = try HolidayCalendar.parse(data, year: year)
                    return String(decoding: data, as: UTF8.self)
                case 404:
                    return nil
                default:
                    continue
                }
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// The shipped schedule with the downloaded years over it; a file that no longer reads
    /// is passed over.
    private static func calendar(_ saved: Saved) -> HolidayCalendar {
        saved.years.reduce(HolidayCalendar.bundled) { calendar, entry in
            guard let year = Int(entry.key),
                  let downloaded = try? HolidayCalendar.parse(Data(entry.value.utf8), year: year)
            else { return calendar }
            return calendar.replacing(with: downloaded)
        }
    }

    private static func dayText(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
