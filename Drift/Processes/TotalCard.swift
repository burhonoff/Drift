import DriftCore
import DriftEngine
import SwiftUI

/// Карточка всего трафика. Видна, пока в таблице не выбран процесс.
struct TotalCard: View {
    let model: AppModel

    @State private var networks: [NetworkKind: Traffic] = [:]

    var body: some View {
        let formatter = model.formatter
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("All Traffic").font(.title3.weight(.semibold))
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    volume("Today", model.snapshot.today, formatter)
                    volume("This Month", model.snapshot.month?.traffic ?? .zero, formatter)
                }
                HistoryCharts(programs: nil, model: model)
                if !networks.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Last 30 Days by Network").font(.headline)
                        ForEach(NetworkKind.allCases, id: \.self) { kind in
                            if let traffic = networks[kind], !traffic.isZero {
                                HStack {
                                    Label(kind.title, systemImage: kind.symbol)
                                    Spacer()
                                    Text(formatter.size(traffic.total))
                                }
                            }
                        }
                    }
                }
                Text("Select a process to see its history.").font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .monospacedDigit()
        .task { await loadNetworks() }
    }

    private func volume(_ title: LocalizedStringKey, _ traffic: Traffic, _ formatter: UnitFormatter) -> some View {
        GridRow {
            Text(title)
            Text(verbatim: "↓ \(formatter.size(traffic.down))").foregroundStyle(Color.download)
            Text(verbatim: "↑ \(formatter.size(traffic.up))").foregroundStyle(Color.upload)
        }
    }

    private func loadNetworks() async {
        while !Task.isCancelled {
            if let report = try? await model.engine?.report(for: .days(HistoryCharts.days(at: Date()))) {
                networks = report.networks
            }
            try? await Task.sleep(for: .seconds(10))
        }
    }
}
