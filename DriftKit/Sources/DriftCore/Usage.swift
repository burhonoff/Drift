import Foundation

/// Расход с разбивкой. `local` и `tunneled` — части `traffic`, а не добавка к нему.
public struct Usage: Equatable, Sendable {
    public var traffic: Traffic
    /// Обмен с устройствами в той же локальной сети.
    public var local: Traffic
    /// Прошло через VPN-туннель.
    public var tunneled: Traffic

    public init(traffic: Traffic = .zero, local: Traffic = .zero, tunneled: Traffic = .zero) {
        self.traffic = traffic
        self.local = local
        self.tunneled = tunneled
    }

    public static let zero = Usage()

    public static func + (lhs: Usage, rhs: Usage) -> Usage {
        Usage(
            traffic: lhs.traffic + rhs.traffic,
            local: lhs.local + rhs.local,
            tunneled: lhs.tunneled + rhs.tunneled
        )
    }

    public static func += (lhs: inout Usage, rhs: Usage) { lhs = lhs + rhs }
}

/// Чей расход: всего компьютера по счётчикам интерфейсов или отдельной программы.
public enum UsageSubject: Hashable, Sendable {
    case total
    case program(ProgramID)
}

/// Пятиминутный отрезок времени. День хранится отдельно, как в `DayKey`:
/// смена часового пояса не должна менять уже записанную историю.
public struct TimeSlot: Hashable, Sendable {
    public static let length: Int64 = 300

    public let day: DayKey
    /// Начало отрезка, секунды Unix.
    public let start: Int64

    public init(day: DayKey, start: Int64) {
        self.day = day
        self.start = start
    }

    public init(date: Date, timeZone: TimeZone) {
        let seconds = Int64(date.timeIntervalSince1970.rounded(.down))
        self.init(day: DayKey(date: date, timeZone: timeZone), start: Self.start(of: seconds, length: Self.length))
    }

    public static func start(of seconds: Int64, length: Int64) -> Int64 {
        seconds - ((seconds % length) + length) % length
    }
}

public struct ProgramUsage: Equatable, Sendable {
    public let program: Program
    public let usage: Usage

    public init(program: Program, usage: Usage) {
        self.program = program
        self.usage = usage
    }
}

/// Приложение вместе со вспомогательными процессами.
public struct GroupUsage: Equatable, Sendable {
    public let group: ProgramGroup
    public let kind: ProgramKind
    public let usage: Usage
    public let members: [ProgramUsage]
}

/// Расход за период: общий счётчик и то, как он раскладывается по программам.
public struct UsageReport: Equatable, Sendable {
    /// По счётчикам физических интерфейсов.
    public let total: Traffic
    /// По убыванию объёма, без VPN-клиентов.
    public let groups: [GroupUsage]
    /// Что VPN-клиенты передали сверх трафика программ внутри туннеля.
    public let vpnOverhead: Traffic
    /// «Не определено»: разница между общим счётчиком и всеми строками. В основном заголовки пакетов.
    public let undetermined: Traffic
    /// Обратный случай: программы насчитали больше общего счётчика. Не прячем и не подгоняем.
    public let excess: Traffic
    /// Общий счётчик по типам сети.
    public var networks: [NetworkKind: Traffic] = [:]

    public static let empty = UsageReport(total: .zero, programs: [])

    public init(total: Traffic, programs: [ProgramUsage]) {
        self.total = total
        let apps = programs.filter { !$0.program.isTunnelCarrier }
        groups = Self.group(apps)

        let carried = programs.filter(\.program.isTunnelCarrier).map(\.usage.traffic).reduce(.zero, +)
        let tunneled = apps.map(\.usage.tunneled).reduce(.zero, +)
        vpnOverhead = carried.isZero ? .zero : carried.subtractingClamped(tunneled)

        let explained = apps.map(\.usage.traffic).reduce(.zero, +) + vpnOverhead
        undetermined = total.subtractingClamped(explained)
        excess = explained.subtractingClamped(total)
    }

    private static func group(_ programs: [ProgramUsage]) -> [GroupUsage] {
        Dictionary(grouping: programs, by: \.program.group.id).values.map { members in
            let sorted = members.sorted(by: order)
            let main = members.first { $0.program.id == $0.program.group.id } ?? sorted[0]
            return GroupUsage(
                group: main.program.group,
                kind: main.program.kind,
                usage: members.map(\.usage).reduce(.zero, +),
                members: sorted
            )
        }
        .sorted {
            ($0.usage.traffic.total, $1.group.id.rawValue) > ($1.usage.traffic.total, $0.group.id.rawValue)
        }
    }

    /// При равном объёме порядок по имени, иначе строки прыгали бы каждую секунду.
    private static func order(_ lhs: ProgramUsage, _ rhs: ProgramUsage) -> Bool {
        (lhs.usage.traffic.total, rhs.program.id.rawValue) > (rhs.usage.traffic.total, lhs.program.id.rawValue)
    }
}
