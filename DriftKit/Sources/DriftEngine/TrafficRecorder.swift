import DriftCore
import DriftMeasurement
import DriftStorage
import Foundation

/// Скорость приложения вместе со вспомогательными процессами.
public struct GroupSpeed: Equatable, Sendable {
    public let group: ProgramGroup
    public let kind: ProgramKind
    public let speed: Speed

    public init(group: ProgramGroup, kind: ProgramKind, speed: Speed) {
        self.group = group
        self.kind = kind
        self.speed = speed
    }
}

/// Настройки, от которых зависит учёт.
public struct EngineSettings: Equatable, Sendable {
    /// День начала расчётного месяца, 1...31.
    public var monthStartDay = 1
    /// Сколько дней хранить историю. `nil` — без ограничения.
    public var keepDays: Int?

    public init(monthStartDay: Int = 1, keepDays: Int? = nil) {
        self.monthStartDay = monthStartDay
        self.keepDays = keepDays
    }
}

/// Общий расход за расчётный месяц.
public struct MonthUsage: Equatable, Sendable {
    public let days: Range<DayKey>
    public let today: DayKey
    /// Первый день месяца, за который есть история.
    public let firstDay: DayKey
    public let networks: [NetworkKind: Traffic]

    public init(days: Range<DayKey>, today: DayKey, firstDay: DayKey, networks: [NetworkKind: Traffic]) {
        self.days = days
        self.today = today
        self.firstDay = firstDay
        self.networks = networks
    }

    public var traffic: Traffic { networks.values.reduce(.zero, +) }

    /// Прогноз к концу месяца. `nil`, если истории пока мало.
    public func forecast(dayFraction: Double) -> UInt64? {
        MonthForecast.total(
            used: traffic.total, month: days, firstDay: firstDay, today: today, dayFraction: dayFraction
        )
    }
}

/// То, что интерфейс получает после каждого замера.
public struct TrafficSnapshot: Equatable, Sendable {
    /// Монотонные секунды, которые идут и во сне.
    public var uptime: TimeInterval = 0
    public var speed = Speed.zero
    public var today = Traffic.zero
    /// За расчётный месяц, включая сегодня. `nil` до первого замера.
    public var month: MonthUsage?
    /// `false`, если `nettop` не работает: тогда есть только общие цифры.
    public var hasProcesses = false
    /// Приложения, которые сейчас обмениваются данными, по убыванию скорости. Без VPN-клиентов.
    public var active: [GroupSpeed] = []
    /// Приложения, которые вышли в сеть впервые за всю историю.
    public var newGroups: [ProgramGroup] = []
    /// Раскладка за сегодня. Каждую секунду приходит, только пока открыто окно, иначе раз в 10 секунд.
    public var todayReport: UsageReport?
    /// Подробности для окна «Все процессы», только пока окно открыто.
    public var programSpeeds: [ProgramID: Speed] = [:]
    public var running: [RunningProcess] = []

    public static let empty = TrafficSnapshot()

    public init() {}
}

/// Логика учёта без таймеров и потоков: время передаётся снаружи, поэтому её легко проверить тестами.
struct TrafficRecorder {
    /// После более долгой паузы (сон, зависание) скорость не показываем: байты накопились
    /// за всё это время, и мгновенной скоростью они не являются. В итоги они попадают.
    static let maximumSpeedInterval = 5.0
    static let flushInterval = 30.0
    static let compactInterval = 6 * 3600.0
    private static let reportInterval = 10.0
    /// Замеры `nettop` приходят раз в 1–2 секунды и не синхронны с опросами,
    /// поэтому пара секунд без новых данных ещё не значит тишину.
    private static let speedLifetime = 4.5

    /// Плановая запись не удалась. Данные остались в памяти, попытка повторится через 30 секунд.
    var onFlushFailure: (Error) -> Void = { _ in }
    /// Открыто окно, которому нужны подробности каждую секунду.
    var isDetailed = false {
        didSet { processes?.setDetailed(isDetailed) }
    }
    var settings = EngineSettings() {
        // Новый срок хранения применяется сразу, а не через несколько часов.
        didSet { if settings.keepDays != oldValue.keepDays { lastCompact = nil } }
    }

    private let counters: InterfaceCountersReading
    private let processes: ProcessTrafficReading?
    private var calculator = DeltaCalculator()
    private var ledger: TrafficLedger
    private var lastSample: TimeInterval?
    private var lastFlush: TimeInterval?
    private var lastCompact: TimeInterval?

    /// Тип сети по имени интерфейса и основная сеть: через неё идёт трафик туннеля.
    private var networks: [String: NetworkKind] = [:]
    private var mainNetwork = NetworkKind.wifi

    private var hasProcesses = false
    private var active: [GroupSpeed] = []
    private var programSpeeds: [ProgramID: Speed] = [:]
    private var lastProcessData: TimeInterval?
    private var lastReport: TimeInterval?

    init(reader: InterfaceCountersReading, processes: ProcessTrafficReading? = nil, store: TrafficStoring) {
        counters = reader
        self.processes = processes
        ledger = TrafficLedger(store: store)
    }

    /// - Parameters:
    ///   - uptime: монотонное время, которое идёт и во сне. Перевод часов на него не влияет.
    ///   - date: обычное время, нужно только чтобы определить день и отрезок.
    mutating func sample(uptime: TimeInterval, date: Date, timeZone: TimeZone) -> TrafficSnapshot {
        let slot = TimeSlot(date: date, timeZone: timeZone)
        ledger.open(slot)

        var snapshot = TrafficSnapshot()
        snapshot.uptime = uptime
        snapshot.speed = recordTotal(uptime: uptime, slot: slot)
        recordProcesses(uptime: uptime, slot: slot)
        saveIfNeeded(uptime: uptime, date: date, day: slot.day)

        snapshot.today = ledger.todayTraffic
        snapshot.month = ledger.month(startDay: settings.monthStartDay)
        snapshot.hasProcesses = hasProcesses
        snapshot.active = active
        snapshot.newGroups = ledger.takeNewGroups()
        if isDetailed || uptime - (lastReport ?? -.infinity) >= Self.reportInterval {
            lastReport = uptime
            snapshot.todayReport = ledger.todayReport()
        }
        if isDetailed {
            snapshot.programSpeeds = programSpeeds
            snapshot.running = hasProcesses ? processes?.runningProcesses() ?? [] : []
        }
        return snapshot
    }

    mutating func flush(uptime: TimeInterval, date: Date) throws {
        lastFlush = uptime
        try ledger.flush(at: Int64(date.timeIntervalSince1970))
    }

    /// Раскладка за период вместе с ещё не записанными секундами.
    mutating func report(for period: UsagePeriod) throws -> UsageReport { try ledger.report(for: period) }

    private mutating func recordTotal(uptime: TimeInterval, slot: TimeSlot) -> Speed {
        guard let current = counters.read() else { return .zero }
        let deltas = calculator.update(with: current)
        for interface in current { networks[interface.name] = interface.kind }
        if let busiest = deltas.max(by: { $0.value.total < $1.value.total })?.key {
            mainNetwork = busiest
        } else if let only = current.first?.kind, !current.contains(where: { $0.kind == mainNetwork }) {
            mainNetwork = only
        }
        for (network, traffic) in deltas {
            ledger.add(Usage(traffic: traffic), to: .total, network: network, in: slot)
        }

        defer { lastSample = uptime }
        return Self.speed(deltas.values.reduce(.zero, +), from: lastSample, to: uptime)
    }

    private mutating func recordProcesses(uptime: TimeInterval, slot: TimeSlot) {
        switch processes?.read(uptime: uptime) ?? .unavailable {
        case .unavailable:
            hasProcesses = false
            active = []
            programSpeeds = [:]
            lastProcessData = nil
        case .noNewData:
            if let lastProcessData, uptime - lastProcessData > Self.speedLifetime {
                active = []
                programSpeeds = [:]
            }
        case .deltas(let deltas):
            hasProcesses = true
            for delta in deltas {
                for (network, usage) in usage(of: delta) {
                    ledger.add(usage, by: delta.program, network: network, in: slot)
                }
            }
            updateActive(deltas, uptime: uptime)
        }
    }

    private func usage(of delta: ProgramDelta) -> [NetworkKind: Usage] {
        var result: [NetworkKind: Usage] = [:]
        for (path, traffic) in delta.traffic {
            switch path {
            case .physical(let interface, let isLocal):
                // Сервер VPN бывает и по частному адресу, но внутри туннеля всё равно интернет.
                let local = isLocal && !delta.program.isTunnelCarrier ? traffic : .zero
                result[networks[interface] ?? mainNetwork, default: .zero] += Usage(traffic: traffic, local: local)
            case .tunnel:
                result[mainNetwork, default: .zero] += Usage(traffic: traffic, tunneled: traffic)
            case .unknown:
                result[mainNetwork, default: .zero] += Usage(traffic: traffic)
            case .ignored:
                break
            }
        }
        return result
    }

    private mutating func updateActive(_ deltas: [ProgramDelta], uptime: TimeInterval) {
        defer { lastProcessData = uptime }
        let programs = deltas.map { delta in
            ProgramUsage(
                program: delta.program,
                usage: Usage(traffic: delta.traffic.filter { $0.key != .ignored }.values.reduce(.zero, +))
            )
        }
        programSpeeds = programs.reduce(into: [:]) { result, item in
            let speed = Self.speed(item.usage.traffic, from: lastProcessData, to: uptime)
            let sum = result[item.program.id] ?? .zero
            result[item.program.id] = Speed(down: sum.down + speed.down, up: sum.up + speed.up)
        }
        active = UsageReport(total: .zero, programs: programs).groups.compactMap { group in
            let speed = Self.speed(group.usage.traffic, from: lastProcessData, to: uptime)
            return speed.total > 0 ? GroupSpeed(group: group.group, kind: group.kind, speed: speed) : nil
        }
    }

    private static func speed(_ traffic: Traffic, from start: TimeInterval?, to end: TimeInterval) -> Speed {
        guard let start, end > start, end - start <= maximumSpeedInterval else { return .zero }
        return Speed(down: Double(traffic.down) / (end - start), up: Double(traffic.up) / (end - start))
    }

    private mutating func saveIfNeeded(uptime: TimeInterval, date: Date, day: DayKey) {
        do {
            if uptime - (lastFlush ?? uptime) >= Self.flushInterval {
                try flush(uptime: uptime, date: date)
            } else if lastFlush == nil {
                lastFlush = uptime
            }
            if uptime - (lastCompact ?? -.infinity) >= Self.compactInterval {
                lastCompact = uptime
                try ledger.compact(at: Int64(date.timeIntervalSince1970), today: day, keepDays: settings.keepDays)
            }
        } catch {
            onFlushFailure(error)
        }
    }
}
