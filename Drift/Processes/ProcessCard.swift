import DriftCore
import DriftEngine
import SwiftUI

/// Карточка процесса: графики, файл, разработчик, описание и действия.
struct ProcessCard: View {
    let row: ProcessRow
    let model: AppModel
    let terminate: () -> Void
    var showTotal: () -> Void = {}

    @State private var signature: CodeSignature?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Button(action: showTotal) { Label("All Traffic", systemImage: "chevron.left") }
                    .buttonStyle(.link)
                header
                if let description { Text(verbatim: description).fixedSize(horizontal: false, vertical: true) }
                numbers
                HistoryCharts(programs: Set(row.programs.map(\.id)), model: model)
                file
                VStack(alignment: .leading, spacing: 8) {
                    ProcessActionButtons(row: row, settings: model.settings, terminate: terminate)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .monospacedDigit()
        .task(id: row.path) {
            signature = nil
            if let path = row.path { signature = await CodeSignature.read(path: path) }
        }
    }

    private var description: String? {
        row.programs.lazy.compactMap { ProcessGuide.description(for: $0.name) }.first { _ in row.kind == .system }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: AppIcons.icon(for: row.path)).resizable().frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.name).font(.title3.weight(.semibold)).lineLimit(2)
                Text(status).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var status: LocalizedStringKey {
        switch row.processes.count {
        case 0: "Not running"
        case 1: "Running, PID \(String(row.processes[0].pid))"
        default: "Running, processes: \(row.processes.count)"
        }
    }

    private var numbers: some View {
        let formatter = model.formatter
        return Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow {
                Label("Download", systemImage: "arrow.down").foregroundStyle(Color.download)
                Text(formatter.processSpeed(row.speed.down))
                Text(formatter.size(row.traffic.down))
            }
            GridRow {
                Label("Upload", systemImage: "arrow.up").foregroundStyle(Color.upload)
                Text(formatter.processSpeed(row.speed.up))
                Text(formatter.size(row.traffic.up))
            }
        }
    }

    private var file: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let signature {
                Text("Developer").font(.headline)
                Text(signature.title)
            }
            if let path = row.path {
                Text("File").font(.headline)
                Text(verbatim: path)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private extension CodeSignature {
    var title: LocalizedStringKey {
        switch self {
        case .apple: "Apple"
        case .developer(let name): "\(name)"
        case .unverified: "Signed, but the developer is not confirmed"
        case .unsigned: "Not signed"
        }
    }
}
