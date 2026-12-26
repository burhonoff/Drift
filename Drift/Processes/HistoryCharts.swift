import Charts
import DriftCore
import DriftEngine
import SwiftUI

/// Два графика: последние 24 часа и последние 30 дней. Для программ или для всего трафика.
struct HistoryCharts: View {
    private struct Bar: Identifiable {
        let date: Date
        let traffic: Traffic
        var id: Date { date }
    }

    private struct History {
        var hours: [Bar] = []
        var days: [Bar] = []
    }

    static let dayCount = 30

    /// `nil` — весь трафик.
    let programs: Set<ProgramID>?
    let model: AppModel

    @State private var history: History?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            chart("Last 24 Hours", bars: history?.hours, unit: .hour)
            chart("By Day", bars: history?.days, unit: .day)
        }
        .task(id: programs) { await load() }
    }

    private func chart(_ title: LocalizedStringKey, bars: [Bar]?, unit: Calendar.Component) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Chart(bars ?? []) { bar in
                BarMark(x: .value("Time", bar.date, unit: unit), y: .value("Volume", Double(bar.traffic.down)))
                    .foregroundStyle(Color.download)
                BarMark(x: .value("Time", bar.date, unit: unit), y: .value("Volume", Double(bar.traffic.up)))
                    .foregroundStyle(Color.upload)
            }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { mark in
                    AxisGridLine()
                    AxisValueLabel {
                        if let value = mark.as(Double.self) { Text(model.formatter.size(UInt64(max(value, 0)))) }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisValueLabel(format: unit == .hour ? .dateTime.hour().minute() : .dateTime.day().month())
                }
            }
            .frame(height: 110)
            .accessibilityLabel(Text(title))
        }
    }

    /// Дни графика, включая сегодняшний.
    static func days(at date: Date) -> Range<DayKey> {
        let today = DayKey(date: date, timeZone: .autoupdatingCurrent)
        return today.adding(days: 1 - dayCount)..<today.adding(days: 1)
    }

    private func load() async {
        history = nil
        while !Task.isCancelled {
            let now = Date()
            let days = Self.days(at: now)
            let dayAgo = Int64(now.timeIntervalSince1970) - 23 * 3600
            if let data = try? await model.engine?.history(of: programs, days: days, hoursSince: dayAgo) {
                guard !Task.isCancelled else { return }
                history = History(
                    hours: (0..<24).map { offset in
                        let start = TimeSlot.start(of: dayAgo + Int64(offset) * 3600, length: 3600)
                        return Bar(
                            date: Date(timeIntervalSince1970: Double(start)), traffic: data.hourly[start] ?? .zero
                        )
                    },
                    days: (0..<Self.dayCount).compactMap { offset in
                        let day = days.lowerBound.adding(days: offset)
                        return day.date.map { Bar(date: $0, traffic: data.daily[day] ?? .zero) }
                    }
                )
            }
            try? await Task.sleep(for: .seconds(10))
        }
    }
}

extension DayKey {
    /// Полночь этого дня по местному времени.
    var date: Date? {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: month, day: day))
    }
}
