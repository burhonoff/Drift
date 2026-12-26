/// Прогноз расхода к концу расчётного месяца.
public enum MonthForecast {
    /// По одному-двум дням прогноз был бы случайным числом.
    static let minimumDays = 3.0

    /// - Parameters:
    ///   - used: расход с начала месяца.
    ///   - firstDay: первый день месяца, за который есть история. Дни до установки не считаем пустыми.
    ///   - dayFraction: какая часть сегодняшнего дня уже прошла, 0...1.
    /// - Returns: `nil`, если истории пока мало.
    public static func total(
        used: UInt64, month: Range<DayKey>, firstDay: DayKey?, today: DayKey, dayFraction: Double
    ) -> UInt64? {
        guard let firstDay, month.contains(today), firstDay <= today else { return nil }
        let start = max(firstDay, month.lowerBound)
        let passed = Double(start.days(to: today)) + min(max(dayFraction, 0), 1)
        guard passed >= minimumDays else { return nil }
        let left = Double(today.days(to: month.upperBound)) - min(max(dayFraction, 0), 1)
        return UInt64(clamping: Int64((Double(used) * (1 + max(left, 0) / passed)).rounded()))
    }
}
