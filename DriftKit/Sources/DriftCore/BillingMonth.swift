import Foundation

/// Расчётный месяц, который начинается в выбранный день (как у тарифа оператора).
///
/// Если такого дня в месяце нет (31 февраля), период начинается в последний день месяца.
public enum BillingMonth {
    /// Полуинтервал `[start, end)`, в который попадает `day`.
    public static func period(containing day: DayKey, startDay: Int) -> Range<DayKey> {
        let current = start(year: day.year, month: day.month, startDay: startDay)
        if day >= current {
            return current..<start(year: day.year, month: day.month + 1, startDay: startDay)
        }
        return start(year: day.year, month: day.month - 1, startDay: startDay)..<current
    }

    private static func start(year: Int, month: Int, startDay: Int) -> DayKey {
        var (year, month) = (year, month)
        if month < 1 { (year, month) = (year - 1, 12) }
        if month > 12 { (year, month) = (year + 1, 1) }
        let day = min(max(startDay, 1), daysIn(month: month, year: year))
        return DayKey(year: year, month: month, day: day)
    }

    private static func daysIn(month: Int, year: Int) -> Int {
        switch month {
        case 4, 6, 9, 11: 30
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        default: 31
        }
    }
}
