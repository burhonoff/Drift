import Charts
import DriftCore
import SwiftUI

extension Color {
    /// Одни и те же цвета направлений во всём приложении.
    static let download = Color.blue
    static let upload = Color.orange
}

/// Скорость за последние пять минут.
struct SpeedChart: View {
    let points: [AppModel.SpeedPoint]
    let formatter: UnitFormatter

    /// Масштаб не меньше 100 КБ/с, иначе фоновый шум выглядел бы как загрузка.
    private static let minimumPeak = 100_000.0

    var body: some View {
        let end = points.last?.date ?? Date()
        let peak = max(points.map { max($0.speed.down, $0.speed.up) }.max() ?? 0, Self.minimumPeak)
        Chart(points) { point in
            AreaMark(x: .value("Time", point.date), y: .value("Speed", point.speed.down), series: .value("", "down"))
                .foregroundStyle(Color.download.opacity(0.18))
            LineMark(x: .value("Time", point.date), y: .value("Speed", point.speed.down), series: .value("", "down"))
                .foregroundStyle(Color.download)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
            LineMark(x: .value("Time", point.date), y: .value("Speed", point.speed.up), series: .value("", "up"))
                .foregroundStyle(Color.upload)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
        }
        .chartXScale(domain: end.addingTimeInterval(-AppModel.chartDuration)...end)
        .chartYScale(domain: 0...peak * 1.05)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(values: [0, peak]) { mark in
                AxisGridLine()
                AxisValueLabel {
                    if let value = mark.as(Double.self), value > 0 { Text(formatter.speed(value)) }
                }
            }
        }
        .accessibilityLabel(Text("Speed over the last 5 minutes"))
    }
}
