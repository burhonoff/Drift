import DriftCore
import Foundation
import Testing

@Suite("Дни и расчётный месяц")
struct PeriodTests {
    private let moscow = TimeZone(identifier: "Europe/Moscow")!

    private func date(_ iso: String) -> Date { try! Date(iso, strategy: .iso8601) }

    @Test("День меняется ровно в местную полночь")
    func midnight() {
        #expect(DayKey(date: date("2026-12-25T20:59:59Z"), timeZone: moscow).description == "2026-12-25")
        #expect(DayKey(date: date("2026-12-25T21:00:00Z"), timeZone: moscow).description == "2026-12-26")
    }

    @Test("Один момент в разных поясах относится к разным дням")
    func timeZones() {
        let moment = date("2026-12-31T22:30:00Z")
        #expect(DayKey(date: moment, timeZone: moscow).description == "2027-01-01")
        #expect(DayKey(date: moment, timeZone: TimeZone(identifier: "America/New_York")!).description == "2026-12-31")
    }

    @Test("Сдвиг дня проходит через границы месяца, года и 29 февраля")
    func adding() {
        #expect(DayKey(year: 2026, month: 12, day: 31).adding(days: 1).description == "2027-01-01")
        #expect(DayKey(year: 2028, month: 3, day: 1).adding(days: -1).description == "2028-02-29")
        #expect(DayKey(year: 2026, month: 3, day: 1).adding(days: -7).description == "2026-02-22")
    }

    @Test("Число дней между датами")
    func daysBetween() {
        let day = DayKey(year: 2026, month: 12, day: 30)
        #expect(day.days(to: DayKey(year: 2027, month: 1, day: 2)) == 3)
        #expect(day.days(to: day) == 0)
        #expect(day.days(to: DayKey(year: 2026, month: 12, day: 1)) == -29)
    }

    /// Месяц 1–31 декабря, половина дня уже прошла.
    private func forecast(_ used: UInt64, first: String, today: String) -> UInt64? {
        MonthForecast.total(
            used: used, month: DayKey("2026-12-01")!..<DayKey("2027-01-01")!,
            firstDay: DayKey(first), today: DayKey(today)!, dayFraction: 0.5
        )
    }

    @Test("Прогноз на месяц считается по дням, за которые есть история")
    func monthForecast() {
        // 15,5 дня из 31 — ровно половина.
        #expect(forecast(100, first: "2026-12-01", today: "2026-12-16") == 200)
        // Учёт начался 11-го: 5,5 дня по 100, осталось 15,5.
        #expect(forecast(550, first: "2026-12-11", today: "2026-12-16") == 2100)
        #expect(forecast(0, first: "2026-12-01", today: "2026-12-16") == 0)
    }

    @Test("Мало истории — прогноза нет")
    func noForecast() {
        #expect(forecast(100, first: "2026-12-14", today: "2026-12-16") == nil)
        #expect(forecast(100, first: "2026-12-13", today: "2026-12-16") != nil)
        #expect(MonthForecast.total(
            used: 1, month: DayKey("2026-12-01")!..<DayKey("2027-01-01")!, firstDay: nil,
            today: DayKey("2026-12-20")!, dayFraction: 0
        ) == nil)
    }

    @Test("Разбор строки", arguments: ["", "2026-13-01", "2026-12", "abc"])
    func invalid(string: String) {
        #expect(DayKey(string) == nil)
    }

    @Test("Начало месяца", arguments: [
        ("2026-12-25", 1, "2026-12-01", "2027-01-01"),
        ("2026-12-25", 25, "2026-12-25", "2027-01-25"),
        ("2026-12-24", 25, "2026-11-25", "2026-12-25"),
        ("2027-01-05", 10, "2026-12-10", "2027-01-10"),
        ("2026-02-28", 31, "2026-02-28", "2026-03-31"),
        ("2026-02-27", 31, "2026-01-31", "2026-02-28"),
        ("2028-02-29", 30, "2028-02-29", "2028-03-30"),
        ("2026-04-30", 31, "2026-04-30", "2026-05-31"),
    ])
    func billingMonth(day: String, startDay: Int, start: String, end: String) {
        let period = BillingMonth.period(containing: DayKey(day)!, startDay: startDay)
        #expect(period.lowerBound.description == start)
        #expect(period.upperBound.description == end)
    }
}
