import DriftCore
import DriftEngine
import DriftMeasurement
import Foundation

/// Строка таблицы «Все процессы»: приложение, его процесс или итоговая строка.
struct ProcessRow: Identifiable {
    enum ID: Hashable {
        case group(ProgramID)
        case program(ProgramID)
        case vpnOverhead
        case undetermined
    }

    let id: ID
    let name: String
    let path: String?
    /// `nil` у итоговых строк.
    let kind: ProgramKind?
    let group: ProgramGroup?
    let programs: [Program]
    let processes: [RunningProcess]
    let speed: Speed
    let traffic: Traffic
    let share: Double
    var children: [ProcessRow] = []

    var isRunning: Bool { !processes.isEmpty }

    // Для сортировки по столбцам.
    var pid: Int32 { processes.map(\.pid).min() ?? .max }
    var speedDown: Double { speed.down }
    var speedUp: Double { speed.up }
    var down: UInt64 { traffic.down }
    var up: UInt64 { traffic.up }
    var total: UInt64 { traffic.total }

    /// Завершать можно только свои процессы и не системные. Права проверяются ещё раз перед самим сигналом.
    @MainActor var canTerminate: Bool {
        guard let kind, kind != .system, group?.id.rawValue != Bundle.main.bundleIdentifier else { return false }
        return processes.contains(where: ProcessControl.canTerminate)
    }
}

enum ProcessPeriod: String, CaseIterable, Identifiable {
    case now, hour, today, week, month

    var id: Self { self }

    /// Дни, которые входят в период. Для «сейчас» и «час» это сегодня.
    func days(today: DayKey, monthStartDay: Int) -> Range<DayKey> {
        let end = today.adding(days: 1)
        return switch self {
        case .now, .hour, .today: today..<end
        case .week: today.adding(days: -6)..<end
        case .month: BillingMonth.period(containing: today, startDay: monthStartDay).lowerBound..<end
        }
    }
}

enum ProcessFilter: String, CaseIterable, Identifiable {
    case apps, system, all

    var id: Self { self }

    func includes(_ kind: ProgramKind) -> Bool {
        switch self {
        case .apps: kind != .system
        case .system: kind == .system
        case .all: true
        }
    }
}

/// Собирает строки таблицы из раскладки за период и текущих скоростей.
@MainActor
struct ProcessRowBuilder {
    let report: UsageReport
    let speeds: [ProgramID: Speed]
    let running: [ProgramID: [RunningProcess]]

    init(report: UsageReport, snapshot: TrafficSnapshot) {
        self.report = report
        speeds = snapshot.programSpeeds
        running = Dictionary(grouping: snapshot.running, by: \.program)
    }

    /// - Parameter only: показать только эти приложения (период «сейчас»).
    func rows(
        filter: ProcessFilter, search: String, only: Set<ProgramID>? = nil,
        order: [KeyPathComparator<ProcessRow>]
    ) -> [ProcessRow] {
        var rows: [ProcessRow] = report.groups.compactMap { usage in
            guard filter.includes(usage.kind), only?.contains(usage.group.id) ?? true else { return nil }
            let members = usage.members.map { row($0) }
            var row = row(usage, members: members)
            guard !search.isEmpty else { return row.sortingChildren(by: order) }
            if matches(row, search) { return row.sortingChildren(by: order) }
            row.children = row.children.filter { matches($0, search) }
            return row.children.isEmpty ? nil : row.sortingChildren(by: order)
        }
        if filter == .all, search.isEmpty, only == nil {
            if !report.vpnOverhead.isZero {
                rows.append(summary(.vpnOverhead, String(localized: "VPN overhead"), report.vpnOverhead))
            }
            if !report.undetermined.isZero {
                rows.append(summary(.undetermined, String(localized: "Undetermined"), report.undetermined))
            }
        }
        return rows.sorted(using: order)
    }

    private func matches(_ row: ProcessRow, _ search: String) -> Bool {
        row.name.localizedCaseInsensitiveContains(search)
            || row.processes.contains { String($0.pid) == search }
    }

    private func share(_ traffic: Traffic) -> Double {
        report.total.total > 0 ? Double(traffic.total) / Double(report.total.total) : 0
    }

    private func row(_ usage: ProgramUsage) -> ProcessRow {
        ProcessRow(
            id: .program(usage.program.id), name: usage.program.name, path: usage.program.path,
            kind: usage.program.kind, group: usage.program.group, programs: [usage.program],
            processes: running[usage.program.id] ?? [], speed: speeds[usage.program.id] ?? .zero,
            traffic: usage.usage.traffic, share: share(usage.usage.traffic)
        )
    }

    private func row(_ usage: GroupUsage, members: [ProcessRow]) -> ProcessRow {
        let speed = members.reduce(Speed.zero) { Speed(down: $0.down + $1.speed.down, up: $0.up + $1.speed.up) }
        // Одинокий процесс не прячем внутрь группы из одной строки.
        return ProcessRow(
            id: .group(usage.group.id), name: usage.group.displayName, path: usage.group.path,
            kind: usage.kind, group: usage.group, programs: members.flatMap(\.programs),
            processes: members.flatMap(\.processes).sorted { $0.pid < $1.pid }, speed: speed,
            traffic: usage.usage.traffic, share: share(usage.usage.traffic),
            children: members.count > 1 ? members : []
        )
    }

    private func summary(_ id: ProcessRow.ID, _ name: String, _ traffic: Traffic) -> ProcessRow {
        ProcessRow(
            id: id, name: name, path: nil, kind: nil, group: nil, programs: [], processes: [],
            speed: .zero, traffic: traffic, share: share(traffic)
        )
    }
}

private extension ProcessRow {
    func sortingChildren(by order: [KeyPathComparator<ProcessRow>]) -> ProcessRow {
        var copy = self
        copy.children.sort(using: order)
        return copy
    }
}
