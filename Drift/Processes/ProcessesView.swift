import DriftCore
import SwiftUI

/// Окно «Все процессы»: таблица и карточка выбранного процесса.
struct ProcessesView: View {
    @Bindable var model: ProcessesModel
    @State private var terminating: ProcessRow?

    var body: some View {
        let rows = model.rows
        let selected = model.selectedRow(in: rows)
        table(rows)
            .safeAreaInset(edge: .bottom, spacing: 0) { summary }
            .inspector(isPresented: $model.showsCard) {
                Group {
                    if let selected, selected.group != nil {
                        ProcessCard(
                            row: selected, model: model.app, terminate: { terminating = selected },
                            showTotal: { model.selection = nil }
                        )
                    } else if let selected {
                        // Строки «VPN» и «Не определено»: это не процессы, у них есть только объяснение.
                        ContentUnavailableView(
                            selected.name, systemImage: selected.symbol, description: selected.explanation
                        )
                    } else {
                        TotalCard(model: model.app)
                    }
                }
                .inspectorColumnWidth(min: 280, ideal: 320, max: 420)
            }
            .toolbar { toolbar }
            .searchable(text: $model.search, prompt: "Name or PID")
            .task(id: model.period) { await model.pollReport() }
            .modifier(TerminateConfirmation(row: $terminating))
            .alert("Something Went Wrong", isPresented: Binding(
                get: { model.error != nil }, set: { if !$0 { model.error = nil } }
            )) {} message: { Text(verbatim: model.error ?? "") }
            .monospacedDigit()
            .frame(minWidth: 980, minHeight: 420)
    }

    private func table(_ rows: [ProcessRow]) -> some View {
        let formatter = model.app.formatter
        return Table(of: ProcessRow.self, selection: $model.selection, sortOrder: $model.order) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { row in
                NameCell(row: row)
            }
            .width(min: 150, ideal: 260)
            TableColumn("PID", value: \.pid) { row in
                NumberCell(Self.pidText(row), isDimmed: true)
            }
            .width(min: 50, ideal: 66, max: 90)
            TableColumn("↓ Speed", value: \.speedDown) { row in
                NumberCell(formatter.processSpeed(row.speedDown), isDimmed: row.speedDown == 0)
            }
            .width(min: 66, ideal: 78, max: 100)
            TableColumn("↑ Speed", value: \.speedUp) { row in
                NumberCell(formatter.processSpeed(row.speedUp), isDimmed: row.speedUp == 0)
            }
            .width(min: 66, ideal: 78, max: 100)
            TableColumn("Downloaded", value: \.down) { NumberCell(formatter.size($0.down)) }
                .width(min: 62, ideal: 70, max: 100)
            TableColumn("Uploaded", value: \.up) { NumberCell(formatter.size($0.up)) }
                .width(min: 62, ideal: 70, max: 100)
            TableColumn("Total", value: \.total) { NumberCell(formatter.size($0.total)) }
                .width(min: 62, ideal: 70, max: 100)
            TableColumn("Share", value: \.share) { row in
                NumberCell(formatter.percent(row.share, decimals: 1))
            }
            .width(min: 46, ideal: 52, max: 70)
        } rows: {
            ForEach(rows) { row in
                if row.children.isEmpty {
                    TableRow(row)
                } else {
                    DisclosureTableRow(row, isExpanded: isExpanded(row.id)) {
                        ForEach(row.children) { TableRow($0) }
                    }
                }
            }
        }
        .contextMenu(forSelectionType: ProcessRow.ID.self) { ids in
            if let id = ids.first, let row = find(id, in: rows), row.group != nil {
                ProcessActionButtons(row: row, settings: model.app.settings) { terminating = row }
            }
        }
        .overlay {
            if rows.isEmpty {
                if model.search.isEmpty {
                    ContentUnavailableView("No Data", systemImage: "network.slash")
                } else {
                    ContentUnavailableView.search(text: model.search)
                }
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Picker("Period", selection: Binding(get: { model.period }, set: { model.selectPeriod($0) })) {
                ForEach(ProcessPeriod.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        ToolbarItem {
            Picker("Show", selection: $model.filter) {
                ForEach(ProcessFilter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
        }
        ToolbarItem {
            Menu {
                Button("Totals…") { export(.totals) }
                Button("By Process…") { export(.processes) }
            } label: {
                Label("Export to CSV", systemImage: "square.and.arrow.up")
            }
        }
        ToolbarItem {
            Button { model.showsCard.toggle() } label: {
                Label("Details", systemImage: "sidebar.right")
            }
        }
    }

    /// Итог за период и разбивка по типам сети.
    private var summary: some View {
        let report = model.report
        let formatter = model.app.formatter
        return HStack(spacing: 14) {
            Text("Total: \(formatter.size(report.total.total))").fontWeight(.semibold)
            Text(verbatim: "↓ \(formatter.size(report.total.down))")
            Text(verbatim: "↑ \(formatter.size(report.total.up))")
            Spacer()
            if model.period == .now {
                Text("Volumes are for today").foregroundStyle(.secondary)
            } else {
                ForEach(NetworkKind.allCases, id: \.self) { kind in
                    if let traffic = report.networks[kind], !traffic.isZero {
                        Label {
                            Text(kind.title) + Text(verbatim: " \(formatter.size(traffic.total))")
                        } icon: {
                            Image(systemName: kind.symbol)
                        }
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func isExpanded(_ id: ProcessRow.ID) -> Binding<Bool> {
        Binding(
            // При поиске раскрываем группы: совпасть мог и вложенный процесс.
            get: { model.expanded.contains(id) || !model.search.isEmpty },
            set: { if $0 { model.expanded.insert(id) } else { model.expanded.remove(id) } }
        )
    }

    private func find(_ id: ProcessRow.ID, in rows: [ProcessRow]) -> ProcessRow? {
        rows.lazy.flatMap { [$0] + $0.children }.first { $0.id == id }
    }

    private static func pidText(_ row: ProcessRow) -> String {
        guard let first = row.processes.first else { return "—" }
        return row.processes.count == 1 ? "\(first.pid)" : "\(first.pid) +\(row.processes.count - 1)"
    }

    private func export(_ kind: CSVExporter.Kind) {
        CSVExporter.export(kind, days: model.days, engine: model.app.engine) { model.error = $0 }
    }
}

private struct NameCell: View {
    let row: ProcessRow

    var body: some View {
        HStack(spacing: 6) {
            if row.kind == nil {
                Image(systemName: row.symbol)
                    .frame(width: 16, height: 16)
            } else {
                Image(nsImage: AppIcons.icon(for: row.path)).resizable().frame(width: 16, height: 16)
            }
            Text(verbatim: row.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(row.isRunning ? .primary : .secondary)
        }
        .help(help)
    }

    private var help: Text {
        row.explanation ?? (row.isRunning ? Text(verbatim: row.path ?? row.name) : Text("Not running"))
    }
}

private extension ProcessRow {
    var symbol: String { id == .vpnOverhead ? "lock.shield" : "questionmark.circle" }

    /// Что значит строка, за которой нет процесса.
    var explanation: Text? {
        switch id {
        case .vpnOverhead: Text("Encryption and service data your VPN adds on top of app traffic.")
        case .undetermined: Text("The difference between the system counter and per-app data. Mostly packet headers.")
        default: nil
        }
    }
}

private struct NumberCell: View {
    let text: String
    let isDimmed: Bool

    init(_ text: String, isDimmed: Bool = false) {
        self.text = text
        self.isDimmed = isDimmed
    }

    var body: some View {
        Text(verbatim: text)
            .foregroundStyle(isDimmed ? .secondary : .primary)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

extension ProcessPeriod {
    var title: LocalizedStringKey {
        switch self {
        case .now: "Now"
        case .hour: "Hour"
        case .today: "Today"
        case .week: "Week"
        case .month: "Month"
        }
    }
}

extension ProcessFilter {
    var title: LocalizedStringKey {
        switch self {
        case .apps: "Apps"
        case .system: "System"
        case .all: "All"
        }
    }
}
