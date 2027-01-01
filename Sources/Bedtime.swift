import Foundation

/// View → Bedtime: a line on the evening, so you can see which videos fit before it.
extension Tonight {
    /// Half past eight in the evening to two at night, as minutes since midnight; -1 is off.
    static let bedtimes = [-1] + Array(stride(from: 20 * 60 + 30, through: 26 * 60, by: 30)).map { $0 % (24 * 60) }

    static func clockMinutes(_ date: Date, calendar: Calendar = .current) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// The next time it is `minutes` past midnight; nil when off, or when that is over 12 hours away
    /// (it has just passed, or it is morning), as the line would say nothing then.
    static func bedtime(_ minutes: Int, after now: Date, calendar: Calendar = .current) -> Date? {
        guard minutes >= 0,
              let next = calendar.nextDate(after: now, matching: DateComponents(hour: minutes / 60 % 24, minute: minutes % 60, second: 0), matchingPolicy: .nextTime),
              next.timeIntervalSince(now) <= 12 * 3600 else { return nil }
        return next
    }

    static func bedtimeTitle(_ minutes: Int, calendar: Calendar = .current) -> String {
        guard minutes >= 0, let date = calendar.date(bySettingHour: minutes / 60 % 24, minute: minutes % 60, second: 0, of: Date()) else { return "Off" }
        return clock(date)
    }

    static func fitLabel(_ count: Int, of total: Int, bedtime: Date) -> String {
        let time = clock(bedtime)
        return count == 0 ? "none fit before \(time)" : count == total ? (total == 1 ? "it fits before \(time)" : "all fit before \(time)") : "\(count) fit before \(time)"
    }
}
