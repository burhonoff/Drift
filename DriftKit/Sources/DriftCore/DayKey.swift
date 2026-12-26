import Foundation

/// Календарный день без часового пояса, например `2026-12-25`.
///
/// День определяется по местному времени в момент замера и больше не пересчитывается,
/// поэтому смена часового пояса не меняет уже записанную историю.
public struct DayKey: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(date: Date, timeZone: TimeZone) {
        let parts = Self.calendar(timeZone).dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year!, month: parts.month!, day: parts.day!)
    }

    public init?(_ string: String) {
        let parts = string.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    public var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

    public static func < (lhs: DayKey, rhs: DayKey) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    public func adding(days: Int) -> DayKey {
        let calendar = Self.calendar(Self.utc)
        let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
        return DayKey(date: calendar.date(byAdding: .day, value: days, to: date)!, timeZone: Self.utc)
    }

    /// Сколько дней до `other`. Отрицательное, если он раньше.
    public func days(to other: DayKey) -> Int {
        func noon(_ day: DayKey) -> Date {
            Self.calendar(Self.utc)
                .date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12))!
        }
        return Int((noon(other).timeIntervalSince(noon(self)) / 86400).rounded())
    }

    private static let utc = TimeZone(secondsFromGMT: 0)!

    /// Ключи всегда григорианские, какой бы календарь ни был выбран в системе.
    private static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}
