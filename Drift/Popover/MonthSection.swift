import DriftCore
import DriftEngine
import SwiftUI

/// Расход за расчётный месяц: остаток до лимита, прогноз и раздача с телефона.
struct MonthSection: View {
    let model: AppModel

    var body: some View {
        let formatter = model.formatter
        let month = model.snapshot.month
        let used = month?.traffic.total ?? 0
        let limits = model.settings.alerts
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("This Month")
                Spacer()
                Text(formatter.size(used))
            }
            .font(.headline)
            if let limit = limits.monthLimit {
                ShareBar(share: Double(used) / Double(limit), color: used >= limit ? .red : .accentColor)
                    .frame(height: 5)
            }
            HStack {
                if let limit = limits.monthLimit {
                    Text(used <= limit
                        ? "\(formatter.size(limit - used)) left of \(formatter.size(limit))"
                        : "Over the limit by \(formatter.size(used - limit))")
                } else if let start = month?.firstDay.date {
                    Text("Since \(start.formatted(.dateTime.day().month(.wide)))")
                }
                Spacer()
                forecast(month, limit: limits.monthLimit)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            if let limit = limits.hotspotLimit {
                HStack {
                    Label("Phone hotspot", systemImage: NetworkKind.hotspot.symbol)
                    Spacer()
                    Text("\(formatter.size(month?.networks[.hotspot]?.total ?? 0)) of \(formatter.size(limit))")
                }
                .font(.callout)
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    /// Строка есть всегда: без неё окно меняло бы высоту.
    @ViewBuilder private func forecast(_ month: MonthUsage?, limit: UInt64?) -> some View {
        if let total = month?.forecast(dayFraction: Self.dayFraction(at: Date())) {
            Text("Forecast: \(model.formatter.size(total))")
                .foregroundStyle(limit.map { total > $0 } == true ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .help("The average per day so far, extended to the end of the month.")
        } else {
            Text("Forecast in a few days")
                .help("Drift needs at least three days of history.")
        }
    }

    private static func dayFraction(at date: Date) -> Double {
        date.timeIntervalSince(Calendar.current.startOfDay(for: date)) / 86400
    }
}
