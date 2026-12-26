import DriftCore
import Foundation

/// Ключ строки истории: когда, чей расход и через какую сеть.
public struct UsageKey: Hashable, Sendable {
    public let slot: TimeSlot
    public let subject: UsageSubject
    public let network: NetworkKind

    public init(slot: TimeSlot, subject: UsageSubject, network: NetworkKind) {
        self.slot = slot
        self.subject = subject
        self.network = network
    }
}

/// За какое время нужна история.
public enum UsagePeriod: Equatable, Sendable {
    /// Полуинтервал местных дней.
    case days(Range<DayKey>)
    /// С момента (секунды Unix) до сейчас, с точностью до отрезка `TimeSlot`. Не глубже двух суток.
    case since(Int64)
}

public protocol TrafficStoring {
    /// Прибавляет расход к уже записанному и запоминает программы. Либо записывается всё, либо ничего.
    func add(_ entries: [UsageKey: Usage], programs: [Program], at time: Int64) throws
    func usage(in period: UsagePeriod) throws -> [UsageSubject: Usage]
    /// Общий счётчик по типам сети.
    func networks(in period: UsagePeriod) throws -> [NetworkKind: Traffic]
    func programs() throws -> [Program]
    /// Первый день периода, за который есть общий счётчик.
    func firstDay(in days: Range<DayKey>) throws -> DayKey?
    /// Расход программ по дням. `nil` — общий счётчик.
    func daily(of programs: Set<ProgramID>?, in days: Range<DayKey>) throws -> [DayKey: Traffic]
    /// Расход программ по часам: ключ — начало часа, секунды Unix. Не глубже 31 дня.
    func hourly(of programs: Set<ProgramID>?, since time: Int64) throws -> [Int64: Traffic]
    /// Подробные записи для экспорта, по дням.
    func records(in days: Range<DayKey>) throws -> [UsageRecord]
    /// Сворачивает старые записи до часов и дней и удаляет те, что старше `keepDays`.
    func compact(now: Int64, today: DayKey, keepDays: Int?) throws
}

/// Строка истории за день для экспорта.
public struct UsageRecord: Equatable, Sendable {
    public let day: DayKey
    /// `nil` для общего счётчика.
    public let program: Program?
    public let network: NetworkKind
    public let usage: Usage

    public init(day: DayKey, program: Program?, network: NetworkKind, usage: Usage) {
        self.day = day
        self.program = program
        self.network = network
        self.usage = usage
    }
}

/// История трафика в SQLite.
///
/// Каждый байт записан ровно в одной строке: сначала в пятиминутной, потом, по мере старения,
/// в часовой и дневной. Поэтому сумма за день не зависит от того, что уже свёрнуто.
public final class TrafficStore: TrafficStoring {
    private static let schemaVersion: Int64 = 2
    /// `resolution` в секундах.
    private static let hour: Int64 = 3600
    private static let day: Int64 = 86400
    /// Пятиминутные записи живут двое суток, часовые — 31 день, дневные — сколько выбрано в настройках.
    private static let slotLifetime: Int64 = 2 * day
    private static let hourLifetimeInDays = 31
    /// Номер «программы», под которым записан общий счётчик.
    private static let totalID: Int64 = 0

    private let database: Database
    private var programIDs: [ProgramID: Int64] = [:]

    public init(path: String) throws {
        database = try Database(path: path)
        try database.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;")
        try migrate()
    }

    public static func inMemory() throws -> TrafficStore { try TrafficStore(path: ":memory:") }

    private func migrate() throws {
        var version: Int64 = 0
        try database.query("PRAGMA user_version") { version = $0.integer(0) }
        guard version <= Self.schemaVersion else {
            throw DatabaseError(code: 0, message: "history was created by a newer version (schema \(version))")
        }
        guard version < Self.schemaVersion else { return }
        try database.transaction {
            try database.execute("""
                CREATE TABLE program (
                    id INTEGER PRIMARY KEY,
                    key TEXT NOT NULL UNIQUE,
                    name TEXT NOT NULL,
                    path TEXT,
                    bundle_id TEXT,
                    group_key TEXT NOT NULL,
                    group_name TEXT NOT NULL,
                    group_path TEXT,
                    kind TEXT NOT NULL,
                    is_tunnel INTEGER NOT NULL,
                    first_seen INTEGER NOT NULL,
                    last_seen INTEGER NOT NULL
                );
                CREATE TABLE usage (
                    resolution INTEGER NOT NULL,
                    start INTEGER NOT NULL,
                    day TEXT NOT NULL,
                    program INTEGER NOT NULL,
                    network TEXT NOT NULL,
                    down INTEGER NOT NULL,
                    up INTEGER NOT NULL,
                    local_down INTEGER NOT NULL,
                    local_up INTEGER NOT NULL,
                    tunnel_down INTEGER NOT NULL,
                    tunnel_up INTEGER NOT NULL,
                    PRIMARY KEY (resolution, start, day, program, network)
                ) WITHOUT ROWID;
                CREATE INDEX usage_by_day ON usage (day);
                """)
            if version == 1 {
                // Первая версия хранила только общий счётчик по дням.
                try database.execute("""
                    INSERT INTO usage SELECT 86400, 0, day, 0, network, down, up, 0, 0, 0, 0 FROM traffic;
                    DROP TABLE traffic;
                    """)
            }
            try database.execute("PRAGMA user_version = \(Self.schemaVersion)")
        }
    }

    // MARK: - Запись

    private static let merge = """
        ON CONFLICT (resolution, start, day, program, network) DO UPDATE SET
            down = down + excluded.down, up = up + excluded.up,
            local_down = local_down + excluded.local_down, local_up = local_up + excluded.local_up,
            tunnel_down = tunnel_down + excluded.tunnel_down, tunnel_up = tunnel_up + excluded.tunnel_up
        """

    public func add(_ entries: [UsageKey: Usage], programs: [Program], at time: Int64) throws {
        guard !entries.isEmpty else { return }
        do {
            try database.transaction {
                for program in programs { try save(program, at: time) }
                for (key, usage) in entries { try add(usage, key: key) }
            }
        } catch {
            // Номера новых программ отменены вместе с транзакцией.
            programIDs.removeAll()
            throw error
        }
    }

    private func save(_ program: Program, at time: Int64) throws {
        try database.query("""
            INSERT INTO program
                (key, name, path, bundle_id, group_key, group_name, group_path, kind, is_tunnel, first_seen, last_seen)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?10)
            ON CONFLICT (key) DO UPDATE SET
                name = excluded.name, path = excluded.path, bundle_id = excluded.bundle_id,
                group_key = excluded.group_key, group_name = excluded.group_name, group_path = excluded.group_path,
                kind = excluded.kind, is_tunnel = excluded.is_tunnel, last_seen = excluded.last_seen
            RETURNING id
            """, [
                .text(program.id.rawValue),
                .text(program.name),
                program.path.map { .text($0) } ?? .null,
                program.bundleID.map { .text($0) } ?? .null,
                .text(program.group.id.rawValue),
                .text(program.group.name),
                program.group.path.map { .text($0) } ?? .null,
                .text(program.kind.rawValue),
                .integer(program.isTunnelCarrier ? 1 : 0),
                .integer(time),
            ]) { programIDs[program.id] = $0.integer(0) }
    }

    private func add(_ usage: Usage, key: UsageKey) throws {
        let program: Int64
        switch key.subject {
        case .total: program = Self.totalID
        case .program(let id):
            guard let number = try number(of: id) else {
                throw DatabaseError(code: 0, message: "unknown program \(id)")
            }
            program = number
        }
        try database.run(
            "INSERT INTO usage VALUES (\(TimeSlot.length), ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) \(Self.merge)",
            [
                .integer(key.slot.start), .text(key.slot.day.description),
                .integer(program), .text(key.network.rawValue),
                .integer(Int64(clamping: usage.traffic.down)), .integer(Int64(clamping: usage.traffic.up)),
                .integer(Int64(clamping: usage.local.down)), .integer(Int64(clamping: usage.local.up)),
                .integer(Int64(clamping: usage.tunneled.down)), .integer(Int64(clamping: usage.tunneled.up)),
            ]
        )
    }

    private func number(of id: ProgramID) throws -> Int64? {
        if let known = programIDs[id] { return known }
        try database.query("SELECT id FROM program WHERE key = ?", [.text(id.rawValue)]) {
            programIDs[id] = $0.integer(0)
        }
        return programIDs[id]
    }

    // MARK: - Чтение

    public func usage(in period: UsagePeriod) throws -> [UsageSubject: Usage] {
        let (condition, values) = Self.filter(period)
        var result: [UsageSubject: Usage] = [:]
        try database.query("""
            SELECT program, program.key, sum(down), sum(up),
                   sum(local_down), sum(local_up), sum(tunnel_down), sum(tunnel_up)
            FROM usage LEFT JOIN program ON program.id = usage.program
            WHERE \(condition) GROUP BY usage.program
            """, values) { row in
            let subject: UsageSubject
            if row.integer(0) == Self.totalID {
                subject = .total
            } else if let key = row.optionalText(1) {
                subject = .program(ProgramID(key))
            } else {
                return
            }
            result[subject] = row.usage(from: 2)
        }
        return result
    }

    public func networks(in period: UsagePeriod) throws -> [NetworkKind: Traffic] {
        let (condition, values) = Self.filter(period)
        var result: [NetworkKind: Traffic] = [:]
        try database.query("""
            SELECT network, sum(down), sum(up) FROM usage
            WHERE program = \(Self.totalID) AND \(condition) GROUP BY network
            """, values) { row in
            if let network = NetworkKind(rawValue: row.text(0)) { result[network] = row.traffic(1) }
        }
        return result
    }

    private static func filter(_ period: UsagePeriod) -> (condition: String, values: [Database.Value]) {
        switch period {
        case .days(let days):
            ("day >= ? AND day < ?", [.text(days.lowerBound.description), .text(days.upperBound.description)])
        case .since(let time):
            ("resolution = \(TimeSlot.length) AND start >= ?",
             [.integer(TimeSlot.start(of: time, length: TimeSlot.length))])
        }
    }

    public func firstDay(in days: Range<DayKey>) throws -> DayKey? {
        var result: DayKey?
        try database.query("""
            SELECT min(day) FROM usage WHERE program = \(Self.totalID) AND day >= ? AND day < ?
            """, [.text(days.lowerBound.description), .text(days.upperBound.description)]) { row in
            result = row.optionalText(0).flatMap { DayKey($0) }
        }
        return result
    }

    /// Номера строк в базе: программы или общий счётчик.
    private func numbers(of programs: Set<ProgramID>?) throws -> [Int64] {
        try programs?.compactMap(number(of:)) ?? [Self.totalID]
    }

    public func daily(of programs: Set<ProgramID>?, in days: Range<DayKey>) throws -> [DayKey: Traffic] {
        var result: [DayKey: Traffic] = [:]
        for number in try numbers(of: programs) {
            try database.query("""
                SELECT day, sum(down), sum(up) FROM usage
                WHERE program = ? AND day >= ? AND day < ? GROUP BY day
                """, [
                    .integer(number), .text(days.lowerBound.description), .text(days.upperBound.description),
                ]) { row in
                if let day = DayKey(row.text(0)) { result[day, default: .zero] += row.traffic(1) }
            }
        }
        return result
    }

    public func hourly(of programs: Set<ProgramID>?, since time: Int64) throws -> [Int64: Traffic] {
        var result: [Int64: Traffic] = [:]
        for number in try numbers(of: programs) {
            try database.query("""
                SELECT start - start % \(Self.hour) AS bucket, sum(down), sum(up) FROM usage
                WHERE program = ? AND resolution <= \(Self.hour) AND start >= ? GROUP BY bucket
                """, [
                    .integer(number), .integer(TimeSlot.start(of: time, length: Self.hour)),
                ]) { result[$0.integer(0), default: .zero] += $0.traffic(1) }
        }
        return result
    }

    public func records(in days: Range<DayKey>) throws -> [UsageRecord] {
        let programs = Dictionary(try programs().map { ($0.id.rawValue, $0) }, uniquingKeysWith: { $1 })
        var result: [UsageRecord] = []
        try database.query("""
            SELECT day, usage.program, program.key, network, sum(down), sum(up),
                   sum(local_down), sum(local_up), sum(tunnel_down), sum(tunnel_up)
            FROM usage LEFT JOIN program ON program.id = usage.program
            WHERE day >= ? AND day < ?
            GROUP BY day, usage.program, network
            ORDER BY day, usage.program <> 0, sum(down) + sum(up) DESC, network
            """, [.text(days.lowerBound.description), .text(days.upperBound.description)]) { row in
            let program = row.optionalText(2).flatMap { programs[$0] }
            guard let day = DayKey(row.text(0)), let network = NetworkKind(rawValue: row.text(3)),
                  program != nil || row.integer(1) == Self.totalID else { return }
            result.append(UsageRecord(day: day, program: program, network: network, usage: row.usage(from: 4)))
        }
        return result
    }

    public func programs() throws -> [Program] {
        var result: [Program] = []
        try database.query("""
            SELECT key, name, path, bundle_id, group_key, group_name, group_path, kind, is_tunnel FROM program
            """) { row in
            result.append(Program(
                id: ProgramID(row.text(0)),
                name: row.text(1),
                path: row.optionalText(2),
                bundleID: row.optionalText(3),
                group: ProgramGroup(id: ProgramID(row.text(4)), name: row.text(5), path: row.optionalText(6)),
                kind: ProgramKind(rawValue: row.text(7)) ?? .tool,
                isTunnelCarrier: row.integer(8) != 0
            ))
        }
        return result
    }

    // MARK: - Сворачивание

    public func compact(now: Int64, today: DayKey, keepDays: Int?) throws {
        // Граница по целому часу, чтобы час сворачивался сразу весь.
        let slotLimit = TimeSlot.start(of: now - Self.slotLifetime, length: Self.hour)
        let dayLimit = today.adding(days: -Self.hourLifetimeInDays)
        try database.transaction {
            try roll(
                into: Self.hour, start: "start - start % \(Self.hour)",
                where: "resolution = \(TimeSlot.length) AND start < ?", .integer(slotLimit)
            )
            try roll(
                into: Self.day, start: "0",
                where: "resolution = \(Self.hour) AND day < ?", .text(dayLimit.description)
            )
            if let keepDays {
                try database.run(
                    "DELETE FROM usage WHERE day < ?", [.text(today.adding(days: -max(keepDays, 1)).description)]
                )
            }
        }
    }

    /// Число строк по подробности. Нужно тестам.
    func rowCounts() throws -> [Int64: Int64] {
        var result: [Int64: Int64] = [:]
        try database.query("SELECT resolution, count(*) FROM usage GROUP BY resolution") {
            result[$0.integer(0)] = $0.integer(1)
        }
        return result
    }

    private func roll(into resolution: Int64, start: String, where condition: String, _ limit: Database.Value) throws {
        try database.run("""
            INSERT INTO usage
            SELECT \(resolution), \(start) AS bucket, day, program, network, sum(down), sum(up),
                   sum(local_down), sum(local_up), sum(tunnel_down), sum(tunnel_up)
            FROM usage WHERE \(condition) GROUP BY bucket, day, program, network
            \(Self.merge)
            """, [limit])
        try database.run("DELETE FROM usage WHERE \(condition)", [limit])
    }
}

private extension Database.Row {
    func traffic(_ column: Int32) -> Traffic {
        Traffic(down: UInt64(clamping: integer(column)), up: UInt64(clamping: integer(column + 1)))
    }

    /// Шесть столбцов подряд: весь трафик, локальный, через туннель.
    func usage(from column: Int32) -> Usage {
        Usage(traffic: traffic(column), local: traffic(column + 2), tunneled: traffic(column + 4))
    }
}
