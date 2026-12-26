import DriftCore
import DriftStorage

/// Копит расход в памяти и периодически переносит его в базу.
///
/// Если запись не удалась, данные остаются в памяти и уйдут в следующий раз.
struct TrafficLedger {
    private let store: TrafficStoring
    private var pending: [UsageKey: Usage] = [:]
    private var changedPrograms: [ProgramID: Program] = [:]
    private var knownPrograms: [ProgramID: Program]?
    private var day: DayKey?
    private var today: [UsageSubject: Usage] = [:]
    private var todayNetworks: [NetworkKind: Traffic] = [:]
    /// Расход с начала расчётного месяца до сегодняшнего дня.
    private var earlierThisMonth: (start: DayKey, today: DayKey, networks: [NetworkKind: Traffic], firstDay: DayKey?)?
    private var newGroups: [ProgramGroup] = []

    init(store: TrafficStoring) {
        self.store = store
    }

    /// Вызывается при каждом замере, даже если расхода не было: так замечаем наступление нового дня.
    mutating func open(_ slot: TimeSlot) {
        if day != slot.day { switchDay(to: slot.day) }
    }

    mutating func add(_ usage: Usage, to subject: UsageSubject, network: NetworkKind, in slot: TimeSlot) {
        open(slot)
        pending[UsageKey(slot: slot, subject: subject, network: network), default: .zero] += usage
        today[subject, default: .zero] += usage
        if subject == .total { todayNetworks[network, default: .zero] += usage.traffic }
    }

    mutating func add(_ usage: Usage, by program: Program, network: NetworkKind, in slot: TimeSlot) {
        changedPrograms[program.id] = program
        loadPrograms()
        if let knownPrograms, knownPrograms[program.id] == nil,
           !knownPrograms.values.contains(where: { $0.group.id == program.group.id }) {
            newGroups.append(program.group)
        }
        knownPrograms?[program.id] = program
        add(usage, to: .program(program.id), network: network, in: slot)
    }

    /// Общий счётчик за день последнего замера.
    var todayTraffic: Traffic { today[.total]?.traffic ?? .zero }

    /// Полная раскладка за тот же день, включая завершённые программы.
    mutating func todayReport() -> UsageReport { report(today, networks: todayNetworks) }

    mutating func report(for period: UsagePeriod) throws -> UsageReport {
        var usage = try store.usage(in: period)
        var networks = try store.networks(in: period)
        for (key, value) in pending {
            let matches = switch period {
            case .days(let days): days.contains(key.slot.day)
            case .since(let time): key.slot.start >= TimeSlot.start(of: time, length: TimeSlot.length)
            }
            guard matches else { continue }
            usage[key.subject, default: .zero] += value
            if key.subject == .total { networks[key.network, default: .zero] += value.traffic }
        }
        return report(usage, networks: networks)
    }

    /// Расчётный месяц, включая сегодняшний день.
    mutating func month(startDay: Int) -> MonthUsage? {
        guard let day else { return nil }
        let days = BillingMonth.period(containing: day, startDay: startDay)
        let earlier = days.lowerBound..<day
        if earlierThisMonth?.start != days.lowerBound || earlierThisMonth?.today != day {
            var networks = (try? store.networks(in: .days(earlier))) ?? [:]
            var firstDay = (try? store.firstDay(in: earlier)) ?? nil
            for (key, usage) in pending where key.subject == .total && earlier.contains(key.slot.day) {
                networks[key.network, default: .zero] += usage.traffic
                firstDay = min(firstDay ?? key.slot.day, key.slot.day)
            }
            earlierThisMonth = (days.lowerBound, day, networks, firstDay)
        }
        return MonthUsage(
            days: days, today: day, firstDay: earlierThisMonth?.firstDay ?? day,
            networks: (earlierThisMonth?.networks ?? [:]).merging(todayNetworks, uniquingKeysWith: +)
        )
    }

    /// Приложения, которых раньше не было в истории. Отдаёт каждое один раз.
    mutating func takeNewGroups() -> [ProgramGroup] {
        defer { newGroups.removeAll() }
        return newGroups
    }

    private mutating func report(
        _ usage: [UsageSubject: Usage], networks: [NetworkKind: Traffic]
    ) -> UsageReport {
        loadPrograms()
        var report = UsageReport(
            total: usage[.total]?.traffic ?? .zero,
            programs: usage.compactMap { subject, usage in
                guard case .program(let id) = subject, let program = knownPrograms?[id] else { return nil }
                return ProgramUsage(program: program, usage: usage)
            }
        )
        report.networks = networks
        return report
    }

    mutating func flush(at time: Int64) throws {
        guard !pending.isEmpty else { return }
        try store.add(pending, programs: Array(changedPrograms.values), at: time)
        pending.removeAll(keepingCapacity: true)
        changedPrograms.removeAll(keepingCapacity: true)
    }

    func compact(at time: Int64, today: DayKey, keepDays: Int?) throws {
        try store.compact(now: time, today: today, keepDays: keepDays)
    }

    private mutating func loadPrograms() {
        guard knownPrograms == nil, let saved = try? store.programs() else { return }
        knownPrograms = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        knownPrograms?.merge(changedPrograms) { $1 }
    }

    /// Новый день не обязательно пустой: после перезапуска или перелёта на запад он уже есть в базе.
    private mutating func switchDay(to newDay: DayKey) {
        let period = UsagePeriod.days(newDay..<newDay.adding(days: 1))
        today = (try? store.usage(in: period)) ?? [:]
        todayNetworks = (try? store.networks(in: period)) ?? [:]
        for (key, usage) in pending where key.slot.day == newDay {
            today[key.subject, default: .zero] += usage
            if key.subject == .total { todayNetworks[key.network, default: .zero] += usage.traffic }
        }
        day = newDay
    }
}
