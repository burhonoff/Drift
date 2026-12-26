import AppKit
import DriftCore
import DriftEngine
import DriftStorage
import UniformTypeIdentifiers

/// Сохраняет историю в CSV. Объёмы в байтах, чтобы их можно было складывать в любой таблице.
@MainActor
enum CSVExporter {
    enum Kind { case totals, processes }

    static func export(
        _ kind: Kind, days: Range<DayKey>, engine: TrafficEngine?, onError: @escaping (String) -> Void
    ) {
        guard let engine else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        let last = days.upperBound.adding(days: -1)
        panel.nameFieldStringValue = "\(kind == .totals ? "traffic" : "traffic-by-process") \(last).csv"
        NSApp.activate()
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    let records = try await engine.records(in: days)
                    try Data(text(kind, records).utf8).write(to: url, options: .atomic)
                } catch {
                    onError(error.localizedDescription)
                }
            }
        }
    }

    /// Заголовки по-английски при любом языке: файл часто читают программы.
    static func text(_ kind: Kind, _ records: [UsageRecord]) -> String {
        switch kind {
        case .totals:
            var csv = CSV(header: ["date", "network", "downloaded_bytes", "uploaded_bytes", "total_bytes"])
            for record in records where record.program == nil {
                csv.append([record.day.description, record.network.rawValue] + numbers(record.usage.traffic))
            }
            return csv.text
        case .processes:
            var csv = CSV(header: [
                "date", "app", "process", "kind", "bundle_id", "path", "network",
                "downloaded_bytes", "uploaded_bytes", "total_bytes",
                "local_network_bytes", "through_vpn_bytes", "is_vpn_client",
            ])
            for record in records {
                guard let program = record.program else { continue }
                csv.append([
                    record.day.description, program.group.name, program.name, program.kind.rawValue,
                    program.bundleID ?? "", program.path ?? "", record.network.rawValue,
                ] + numbers(record.usage.traffic) + [
                    String(record.usage.local.total), String(record.usage.tunneled.total),
                    program.isTunnelCarrier ? "yes" : "no",
                ])
            }
            return csv.text
        }
    }

    private static func numbers(_ traffic: Traffic) -> [String] {
        [String(traffic.down), String(traffic.up), String(traffic.total)]
    }
}
